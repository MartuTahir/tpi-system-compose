package org.tpi.variant;

import java.lang.instrument.Instrumentation;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.Callable;
import java.util.concurrent.Executors;
import java.util.concurrent.ScheduledExecutorService;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.LongAdder;
import net.bytebuddy.agent.builder.AgentBuilder;
import net.bytebuddy.asm.Advice;
import net.bytebuddy.utility.JavaModule;
import static net.bytebuddy.matcher.ElementMatchers.*;

/** Platform-owned Kafka routing for a single team variant. */
public final class Agent {
    public static final String PREFIX = "[TPI-ROUTED]";
    public static final String HEADER = "X-Tpi-Variant";
    public static final ThreadLocal<String> CONTEXT = new ThreadLocal<>();
    public static final LongAdder PRODUCED = new LongAdder();
    public static final LongAdder CONSUMED = new LongAdder();
    public static final LongAdder SKIPPED = new LongAdder();
    public static final Set<String> GROUPS = java.util.concurrent.ConcurrentHashMap.newKeySet();
    private static final AtomicBoolean WARNING_EMITTED = new AtomicBoolean();
    private static final AtomicInteger SUMMARY_LINES = new AtomicInteger();
    private static volatile ScheduledExecutorService summaryExecutor;
    public static volatile boolean listenerObserved;
    private static volatile boolean producerObserved;
    private static volatile boolean consumerConfigObserved;
    private static volatile boolean installationComplete;
    public static volatile boolean enabled;
    public static volatile boolean unsupported;
    public static String identity;
    public static Set<String> declaredHints = Set.of();

    private Agent() {}

    public static void premain(String ignored, Instrumentation instrumentation) {
        String configured = trim(System.getenv("APP_VARIANT"));
        if (configured.isEmpty()) {
            System.err.println(PREFIX + " inactive: APP_VARIANT is empty");
            return;
        }
        try {
            if (Runtime.version().feature() < 21) {
                failClosed("Java 21 or newer is required");
                return;
            }
            String group = trim(System.getenv("APP_VARIANT_GROUP"));
            identity = group.isEmpty() ? configured : group;
            declaredHints = parseHints(configured);

            AgentBuilder.Listener listener = new AgentBuilder.Listener.Adapter() {
                @Override
                public void onTransformation(net.bytebuddy.description.type.TypeDescription typeDescription,
                        ClassLoader classLoader, JavaModule module, boolean loaded,
                        net.bytebuddy.dynamic.DynamicType dynamicType) {
                    switch (typeDescription.getName()) {
                        case "org.springframework.kafka.listener.adapter.RecordMessagingMessageListenerAdapter" -> listenerObserved = true;
                        case "org.apache.kafka.clients.producer.KafkaProducer" -> producerObserved = true;
                        case "org.apache.kafka.clients.consumer.ConsumerConfig" -> consumerConfigObserved = true;
                        default -> { }
                    }
                }

                @Override
                public void onError(String typeName, ClassLoader classLoader, JavaModule module,
                        boolean loaded, Throwable throwable) {
                    rethrowFatal(throwable);
                    failClosed("instrumentation failed for " + typeName + " ("
                            + throwable.getClass().getSimpleName() + ")");
                }
            };

            new AgentBuilder.Default()
                    .with(listener)
                    .ignore(nameStartsWith("net.bytebuddy.").or(nameStartsWith("org.tpi.variant.")))
                    .type(named("org.springframework.web.servlet.FrameworkServlet"))
                    .transform((builder, type, typeLoader, module, domain) -> builder.visit(
                            Advice.to(HttpAdvice.class).on(named("processRequest").and(takesArguments(2)))))
                    .type(named("org.springframework.scheduling.concurrent.ThreadPoolTaskExecutor")
                            .or(named("org.springframework.core.task.SimpleAsyncTaskExecutor"))
                            .or(named("org.springframework.scheduling.concurrent.ThreadPoolTaskScheduler")))
                    .transform((builder, type, typeLoader, module, domain) -> builder.visit(
                            Advice.to(AsyncAdvice.class).on(isMethod().and(takesArgument(0,
                                    named("java.lang.Runnable").or(named("java.util.concurrent.Callable")))))))
                    .type(named("org.apache.kafka.clients.producer.KafkaProducer"))
                    .transform((builder, type, typeLoader, module, domain) -> {
                        if (type.getDeclaredMethods().filter(named("send").and(takesArguments(2))).isEmpty()) {
                            unsupported("KafkaProducer send API changed");
                            return builder;
                        }
                        return builder.visit(Advice.to(ProducerAdvice.class).on(
                                named("send").and(takesArguments(2))));
                    })
                    .type(named("org.apache.kafka.clients.consumer.ConsumerConfig"))
                    .transform((builder, type, typeLoader, module, domain) -> {
                        if (type.getDeclaredMethods().filter(isConstructor().and(takesArgument(0, Map.class))).isEmpty()) {
                            unsupported("Kafka ConsumerConfig constructor API changed");
                            return builder;
                        }
                        return builder.visit(Advice.to(GroupAdvice.class).on(
                                isConstructor().and(takesArgument(0, Map.class))));
                    })
                    .type(named("org.springframework.kafka.listener.adapter.RecordMessagingMessageListenerAdapter"))
                    .transform((builder, type, typeLoader, module, domain) -> {
                        if (type.getDeclaredMethods().filter(named("onMessage").and(takesArgument(0,
                                named("org.apache.kafka.clients.consumer.ConsumerRecord")))).isEmpty()) {
                            unsupported("Spring Kafka record listener API changed");
                            return builder;
                        }
                        return builder.visit(Advice.to(ListenerAdvice.class).on(named("onMessage").and(
                                takesArgument(0, named("org.apache.kafka.clients.consumer.ConsumerRecord")))));
                    })
                    .type(named("org.apache.kafka.clients.consumer.KafkaConsumer"))
                    .transform((builder, type, typeLoader, module, domain) -> builder.visit(
                            Advice.to(ConsumerAdvice.class).on(named("poll").and(returns(
                                    named("org.apache.kafka.clients.consumer.ConsumerRecords"))))))
                    .type(named("org.springframework.web.reactive.DispatcherHandler")
                            .or(named("org.springframework.kafka.listener.adapter.BatchMessagingMessageListenerAdapter")))
                    .transform((builder, type, typeLoader, module, domain) -> builder.visit(
                            Advice.to(UnsupportedAdvice.class).on(isConstructor())))
                    .installOn(instrumentation);
            enabled = true;
            installationComplete = true;
            System.err.println(PREFIX + " installed identity=" + identity + " hints=" + String.join(",", declaredHints));
            startSummary();
        } catch (Throwable throwable) {
            rethrowFatal(throwable);
            failClosed("agent installation failed (" + throwable.getClass().getSimpleName() + ")");
        }
    }

    public static void rethrowFatal(Throwable throwable) {
        if (throwable instanceof VirtualMachineError error) throw error;
        if (throwable instanceof ThreadDeath death) throw death;
    }

    private static void failClosed(String reason) {
        unsupported = true;
        if (installationComplete) enabled = true;
        warnOnce("routing disabled; variant records will be skipped: " + reason);
    }

    public static void warnOnce(String message) {
        if (WARNING_EMITTED.compareAndSet(false, true)) System.err.println(PREFIX + " warning: " + message);
    }

    public static void unsupported(String reason) {
        unsupported = true;
        warnOnce("routing disabled; variant records will be skipped: " + reason);
    }

    private static void startSummary() {
        summaryExecutor = Executors.newSingleThreadScheduledExecutor(task -> {
            Thread thread = new Thread(task, "tpi-routed-summary");
            thread.setDaemon(true);
            return thread;
        });
        summaryExecutor.scheduleAtFixedRate(Agent::printSummary, 60, 60, TimeUnit.SECONDS);
        Runtime.getRuntime().addShutdownHook(new Thread(() -> {
            ScheduledExecutorService executor = summaryExecutor;
            if (executor != null) executor.shutdownNow();
            printSummary();
        }, "tpi-routed-shutdown"));
    }

    private static void printSummary() {
        if (SUMMARY_LINES.getAndIncrement() < 60) {
            System.err.println(PREFIX + " totals produced=" + PRODUCED.sum() + " consumed=" + CONSUMED.sum()
                    + " skipped=" + SKIPPED.sum() + " unsupported=" + unsupported);
        }
    }

    public static String trim(String value) { return value == null ? "" : value.trim(); }

    public static Set<String> parseHints(String value) {
        Set<String> hints = new HashSet<>();
        for (String hint : value.split(",")) {
            String normalized = trim(hint);
            if (!normalized.isEmpty()) hints.add(normalized);
        }
        return Set.copyOf(hints);
    }

    public static String selectHint(String header, Set<String> hints) {
        if (header == null) return null;
        for (String candidate : header.split(",")) {
            String normalized = trim(candidate);
            if (hints.contains(normalized)) return normalized;
        }
        return null;
    }

    public static boolean routingEnabled() { return enabled; }

    public static Object call(Object target, String method, Class<?>[] parameterTypes, Object... arguments) throws Exception {
        return target.getClass().getMethod(method, parameterTypes).invoke(target, arguments);
    }

    public static String recordHint(Object record) throws Exception {
        Object headers = call(record, "headers", new Class<?>[0]);
        Object header = call(headers, "lastHeader", new Class<?>[]{String.class}, HEADER);
        if (header == null) return null;
        return new String((byte[]) call(header, "value", new Class<?>[0]), StandardCharsets.UTF_8);
    }

    public static String previousContext() { return CONTEXT.get(); }
    public static void restore(String value) { if (value == null) CONTEXT.remove(); else CONTEXT.set(value); }

    public static final class HttpAdvice {
        @Advice.OnMethodEnter
        public static String enter(@Advice.Argument(0) Object request) {
            if (!enabled || unsupported) return null;
            String old = previousContext();
            try {
                String value = (String) call(request, "getHeader", new Class<?>[]{String.class}, HEADER);
                restore(selectHint(value, declaredHints));
            } catch (Throwable throwable) {
                rethrowFatal(throwable);
                unsupported("could not inspect HTTP variant header");
                restore(null);
            }
            return old;
        }

        @Advice.OnMethodExit(onThrowable = Throwable.class)
        public static void exit(@Advice.Enter String old) { if (enabled) restore(old); }
    }

    public static Object wrap(Object task) {
        String captured = CONTEXT.get();
        if (task instanceof Runnable runnable) return (Runnable) () -> {
            String old = previousContext();
            try { restore(captured); runnable.run(); } finally { restore(old); }
        };
        if (task instanceof Callable<?> callable) return (Callable<Object>) () -> {
            String old = previousContext();
            try { restore(captured); return callable.call(); } finally { restore(old); }
        };
        return task;
    }

    public static final class AsyncAdvice {
        @Advice.OnMethodEnter
        public static void enter(@Advice.Argument(value = 0, readOnly = false,
                typing = net.bytebuddy.implementation.bytecode.assign.Assigner.Typing.DYNAMIC) Object task) {
            if (enabled && !unsupported) task = wrap(task);
        }
    }

    public static final class ProducerAdvice {
        @Advice.OnMethodEnter(skipOn = Advice.OnNonDefaultValue.class)
        public static boolean enter(@Advice.Argument(0) Object record) {
            if (!enabled) return false;
            if (unsupported) return true;
            try {
                String value = CONTEXT.get();
                if (value == null || value.isBlank()) value = identity;
                Object headers = call(record, "headers", new Class<?>[0]);
                call(headers, "remove", new Class<?>[]{String.class}, HEADER);
                call(headers, "add", new Class<?>[]{String.class, byte[].class}, HEADER,
                        value.getBytes(StandardCharsets.UTF_8));
                PRODUCED.increment();
                return false;
            } catch (Throwable throwable) {
                rethrowFatal(throwable);
                unsupported("could not add Kafka variant header; publication suppressed");
                return true;
            }
        }
    }

    public static final class GroupAdvice {
        @Advice.OnMethodEnter
        public static void enter(@Advice.Argument(value = 0, readOnly = false) Map<String, Object> configs) {
            if (!enabled || configs == null) return;
            try {
                if (!listenerObserved) unsupported("Spring Kafka record listener adapter is unavailable");
                configs = new java.util.HashMap<>(configs);
                Object configured = configs.get("group.id");
                if (configured == null) {
                    warnOnce("consumer has no group.id; routed mode cannot isolate this consumer");
                    unsupported("consumer has no group.id");
                    return;
                }
                String group = routedGroup(configured.toString(), identity);
                configs.put("group.id", group);
                configs.put("auto.offset.reset", "latest");
                if (GROUPS.add(group)) System.err.println(PREFIX + " consumer group=" + group
                        + " auto.offset.reset=latest");
            } catch (Throwable throwable) {
                rethrowFatal(throwable);
                unsupported("could not add the Kafka group suffix (" + throwable + ")");
            }
        }
    }

    public static final class ListenerAdvice {
        @Advice.OnMethodEnter(skipOn = Advice.OnNonDefaultValue.class)
        public static boolean enter(@Advice.Argument(0) Object record,
                @Advice.Argument(value = 1, optional = true) Object acknowledgment,
                @Advice.Local("previous") String previous) {
            if (!enabled) return false;
            previous = null;
            restore(null);
            if (unsupported) return skip(acknowledgment);
            try {
                String hint = recordHint(record);
                if (hint == null || !declaredHints.contains(hint)) {
                    SKIPPED.increment();
                    return skip(acknowledgment);
                }
                previous = null;
                restore(hint);
                CONSUMED.increment();
                return false;
            } catch (Throwable throwable) {
                rethrowFatal(throwable);
                SKIPPED.increment();
                unsupported("could not inspect Kafka record routing header");
                return skip(acknowledgment);
            }
        }

        public static boolean skip(Object acknowledgment) {
            if (acknowledgment != null) {
                try {
                    try {
                        Class<?> api = Class.forName("org.springframework.kafka.support.Acknowledgment", false,
                                acknowledgment.getClass().getClassLoader());
                        api.getMethod("acknowledge").invoke(acknowledgment);
                    } catch (ClassNotFoundException exception) {
                        call(acknowledgment, "acknowledge", new Class<?>[0]);
                    }
                }
                catch (Throwable throwable) {
                    rethrowFatal(throwable);
                    unsupported("manual acknowledgment failed while skipping a record");
                }
            }
            return true;
        }

        @Advice.OnMethodExit(onThrowable = Throwable.class)
        public static void exit(@Advice.Local("previous") String previous,
                @Advice.Thrown Throwable thrown) {
            if (thrown == null) restore(previous);
            // Keep the record hint through Spring's same-thread retry/DLT handling after listener failure.
        }
    }

    /** Test hook kept package-private; it does not load any Spring or Kafka classes. */
    public static boolean accepts(String tag, Set<String> hints) { return tag != null && hints.contains(tag); }

    public static String routedGroup(String base, String variant) {
        String suffix = ".variant." + variant;
        return base.endsWith(suffix) ? base : base + suffix;
    }

    public static final class UnsupportedAdvice {
        @Advice.OnMethodEnter
        public static void enter(@Advice.Origin("#t") String typeName) {
            if (!enabled || unsupported) return;
            unsupported("unsupported API instantiated (" + typeName + ")");
        }
    }

    public static final class ConsumerAdvice {
        @Advice.OnMethodEnter(skipOn = Advice.OnNonDefaultValue.class)
        public static boolean enter() { return enabled && unsupported; }

        @Advice.OnMethodExit
        public static void exit(@Advice.Enter boolean skipped, @Advice.Origin Class<?> consumerType,
                @Advice.Return(readOnly = false,
                        typing = net.bytebuddy.implementation.bytecode.assign.Assigner.Typing.DYNAMIC) Object records) {
            if (!skipped) return;
            try {
                Class<?> recordsType = Class.forName("org.apache.kafka.clients.consumer.ConsumerRecords", false,
                        consumerType.getClassLoader());
                records = recordsType.getMethod("empty").invoke(null);
            } catch (Throwable throwable) {
                rethrowFatal(throwable);
                throw new IllegalStateException("routed mode is disabled and Kafka poll could not be suppressed", throwable);
            }
        }
    }
}
