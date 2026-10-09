package org.tpi.variant;

import java.lang.instrument.Instrumentation;
import java.nio.charset.StandardCharsets;
import java.util.HashSet;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.Callable;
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
        String group = trim(System.getenv("APP_VARIANT_GROUP"));
        identity = group.isEmpty() ? configured : group;
        declaredHints = parseHints(configured);
        enabled = true;

        AgentBuilder.Listener listener = new AgentBuilder.Listener.Adapter() {
            @Override
            public void onError(String typeName, ClassLoader loader, JavaModule module,
                    boolean loaded, Throwable throwable) {
                System.err.println(PREFIX + " warning: instrumentation failed for " + typeName + " ("
                        + throwable.getClass().getSimpleName() + "); routing may be unavailable");
            }
        };

        new AgentBuilder.Default()
                .with(listener)
                .ignore(nameStartsWith("net.bytebuddy.").or(nameStartsWith("org.tpi.variant.")))
                .type(named("org.springframework.web.servlet.FrameworkServlet"))
                .transform((builder, type, loader, module, domain) -> builder.visit(
                        Advice.to(HttpAdvice.class).on(named("processRequest").and(takesArguments(2)))))
                .type(named("org.springframework.scheduling.concurrent.ThreadPoolTaskExecutor")
                        .or(named("org.springframework.core.task.SimpleAsyncTaskExecutor"))
                        .or(named("org.springframework.scheduling.concurrent.ThreadPoolTaskScheduler")))
                .transform((builder, type, loader, module, domain) -> builder.visit(
                        Advice.to(AsyncAdvice.class).on(isMethod().and(takesArgument(0,
                                named("java.lang.Runnable").or(named("java.util.concurrent.Callable")))))))
                .type(named("org.apache.kafka.clients.producer.KafkaProducer"))
                .transform((builder, type, loader, module, domain) -> builder.visit(
                        Advice.to(ProducerAdvice.class).on(named("send").and(takesArguments(2)))))
                .type(named("org.apache.kafka.clients.consumer.ConsumerConfig"))
                .transform((builder, type, loader, module, domain) -> builder.visit(
                        Advice.to(GroupAdvice.class).on(isConstructor().and(takesArgument(0, Map.class)))))
                .type(named("org.springframework.kafka.listener.adapter.RecordMessagingMessageListenerAdapter"))
                .transform((builder, type, loader, module, domain) -> builder.visit(
                        Advice.to(ListenerAdvice.class).on(named("onMessage").and(takesArgument(0,
                                named("org.apache.kafka.clients.consumer.ConsumerRecord"))))))
                .type(named("org.springframework.web.reactive.DispatcherHandler")
                        .or(named("org.springframework.kafka.listener.adapter.BatchMessagingMessageListenerAdapter")))
                .transform((builder, type, loader, module, domain) -> builder.visit(
                        Advice.to(UnsupportedAdvice.class).on(isConstructor())))
                .installOn(instrumentation);
        System.err.println(PREFIX + " installed identity=" + identity + " hints=" + String.join(",", declaredHints));
        Runtime.getRuntime().addShutdownHook(new Thread(() -> System.err.println(PREFIX
                + " totals produced=" + PRODUCED.sum() + " consumed=" + CONSUMED.sum()
                + " skipped=" + SKIPPED.sum()), "tpi-routed-summary"));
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

    public static boolean routingEnabled() { return enabled && !unsupported; }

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
            if (!routingEnabled()) return null;
            String old = previousContext();
            try {
                String value = (String) call(request, "getHeader", new Class<?>[]{String.class}, HEADER);
                restore(selectHint(value, declaredHints));
            } catch (Exception exception) {
                System.err.println(PREFIX + " warning: could not read HTTP variant header");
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
            if (routingEnabled()) task = wrap(task);
        }
    }

    public static final class ProducerAdvice {
        @Advice.OnMethodEnter
        public static void enter(@Advice.Argument(0) Object record) {
            if (!routingEnabled()) return;
            try {
                String value = CONTEXT.get();
                if (value == null || value.isBlank()) value = identity;
                Object headers = call(record, "headers", new Class<?>[0]);
                call(headers, "remove", new Class<?>[]{String.class}, HEADER);
                call(headers, "add", new Class<?>[]{String.class, byte[].class}, HEADER,
                        value.getBytes(StandardCharsets.UTF_8));
                PRODUCED.increment();
            } catch (Exception exception) {
                System.err.println(PREFIX + " warning: could not add Kafka variant header");
            }
        }
    }

    public static final class GroupAdvice {
        @Advice.OnMethodEnter
        public static void enter(@Advice.Argument(value = 0, readOnly = false) Map<String, Object> configs) {
            if (!routingEnabled() || configs == null) return;
            try {
                configs = new java.util.HashMap<>(configs);
                Object configured = configs.get("group.id");
                if (configured == null) return;
                String group = configured.toString();
                group = routedGroup(group, identity);
                configs.put("group.id", group);
                configs.put("auto.offset.reset", "latest");
                if (GROUPS.add(group)) System.err.println(PREFIX + " consumer group=" + group
                        + " auto.offset.reset=latest");
            } catch (Exception exception) {
                System.err.println(PREFIX + " warning: could not add the Kafka group suffix");
            }
        }
    }

    public static final class ListenerAdvice {
        @Advice.OnMethodEnter(skipOn = Advice.OnNonDefaultValue.class)
        public static boolean enter(@Advice.Argument(0) Object record,
                @Advice.Local("previous") String previous) {
            if (!routingEnabled()) return false;
            try {
                previous = previousContext();
                String hint = recordHint(record);
                restore(hint);
                if (hint == null || !declaredHints.contains(hint)) {
                    SKIPPED.increment();
                    System.err.println(PREFIX + " skipped untagged or foreign record; skipped=" + SKIPPED.sum());
                    return true;
                }
                CONSUMED.increment();
                return false;
            } catch (Exception exception) {
                System.err.println(PREFIX + " warning: listener routing failed; invoking handler without routing");
                return false;
            }
        }

        @Advice.OnMethodExit(onThrowable = Throwable.class)
        public static void exit(@Advice.Local("previous") String previous) { if (enabled) restore(previous); }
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
            unsupported = true;
            System.err.println(PREFIX + " warning: unsupported API instantiated (" + typeName
                    + "); routing disabled for this process");
        }
    }
}
