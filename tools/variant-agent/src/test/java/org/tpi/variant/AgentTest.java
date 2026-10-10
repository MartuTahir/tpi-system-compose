package org.tpi.variant;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.util.HashMap;
import java.util.Set;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

class AgentTest {
    @BeforeEach
    void resetAgentState() {
        Agent.enabled = false;
        Agent.passive = false;
        Agent.unsupported = false;
        Agent.listenerObserved = false;
        Agent.identity = null;
        Agent.declaredHints = Set.of();
        Agent.CONTEXT.remove();
    }

    @Test
    void passiveModeUsesVariantGrammarWithoutInstanceIdentity() {
        assertTrue(Agent.validHint("alice-2"));
        assertFalse(Agent.validHint("Alice"));
        assertFalse(Agent.validHint("clear"));
        assertFalse(Agent.validHint("two words"));
        assertEquals("alice-2", Agent.selectValidHint("bad value, alice-2"));
    }

    @Test
    void passiveProducerDoesNothingWithoutContextEvenWhenIdentityExists() throws Exception {
        Agent.enabled = true;
        Agent.passive = true;
        Agent.unsupported = false;
        Agent.identity = "should-never-be-used";
        Agent.CONTEXT.remove();
        Record record = new Record(null);
        assertFalse(Agent.ProducerAdvice.enter(record));
        assertEquals(null, Agent.recordHint(record));
    }

    @Test
    void passiveProducerPropagatesContextAndInstrumentationFailureDoesNotSuppressSend() throws Exception {
        Agent.enabled = true;
        Agent.passive = true;
        Agent.unsupported = false;
        Agent.CONTEXT.set("alice");
        Record record = new Record(null);
        assertFalse(Agent.ProducerAdvice.enter(record));
        assertEquals("alice", Agent.recordHint(record));

        Agent.CONTEXT.set("alice");
        assertFalse(Agent.ProducerAdvice.enter(new Object()));
        assertFalse(Agent.enabled);
        Agent.CONTEXT.remove();
    }

    @Test
    void passiveListenerPropagatesHeaderForHandlerAndRestoresContext() throws Exception {
        Agent.enabled = true;
        Agent.passive = true;
        Agent.unsupported = false;
        Agent.CONTEXT.remove();
        assertFalse(Agent.ListenerAdvice.enter(new Record("alice"), null, null));
        assertEquals("alice", Agent.CONTEXT.get());
        Agent.ListenerAdvice.exit(null, null);
        assertEquals(null, Agent.CONTEXT.get());
        Agent.CONTEXT.remove();
    }

    @Test
    void passiveListenerProcessesTaggedAndUntaggedRecordsWithoutAcknowledgingOrFiltering() {
        Agent.enabled = true;
        Agent.passive = true;
        Agent.unsupported = false;
        Acknowledgment acknowledgment = new Acknowledgment();
        for (String tag : new String[]{"alice", null, "bob"}) {
            assertFalse(Agent.ListenerAdvice.enter(new Record(tag), acknowledgment, null));
            Agent.ListenerAdvice.exit(null, null);
        }
        assertEquals(0, acknowledgment.count);
    }

    @Test
    void passiveListenerInspectionFailureDisablesAgentAndStillRunsHandler() {
        Agent.enabled = true;
        Agent.passive = true;
        Agent.unsupported = false;
        assertFalse(Agent.ListenerAdvice.enter(new Object(), null, null));
        assertFalse(Agent.enabled);
        assertFalse(Agent.passive);
    }

    @Test
    void outboxWithoutPersistedHintLosesContextAfterRestart() throws Exception {
        Agent.enabled = true;
        Agent.passive = true;
        Agent.unsupported = false;
        Agent.CONTEXT.set("alice");
        OutboxRow row = new OutboxRow("payload only");
        Agent.CONTEXT.remove(); // A later outbox poll has no request or record context to restore.
        Record replayed = new Record(null);
        assertFalse(Agent.ProducerAdvice.enter(replayed));
        assertEquals(null, Agent.recordHint(replayed));
        assertEquals("payload only", row.payload());
    }

    @Test
    void listenerInspectionFailureMustNotInvokeTheHandler() {
        Agent.enabled = true;
        Agent.unsupported = false;
        Agent.declaredHints = Set.of("alice");
        Object unreadableRecord = new Object() {
            public Object headers() { throw new IllegalStateException("inaccessible headers"); }
        };
        assertTrue(Agent.ListenerAdvice.enter(unreadableRecord, null, null));
    }

    @Test
    void acceptsOnlyDeclaredHint() {
        assertTrue(Agent.accepts("alice", Set.of("alice", "bob")));
        assertFalse(Agent.accepts("carol", Set.of("alice", "bob")));
        assertFalse(Agent.accepts(null, Set.of("alice", "bob")));
    }

    @Test
    void selectsFirstDeclaredHintFromHttpHeader() {
        assertEquals("bob", Agent.selectHint("carol, bob, alice", Set.of("alice", "bob")));
        assertEquals("alice", Agent.selectHint(" alice ", Set.of("alice", "bob")));
        assertEquals(null, Agent.selectHint("carol", Set.of("alice", "bob")));
        assertEquals(null, Agent.selectHint(null, Set.of("alice", "bob")));
    }

    @Test
    void fixedGroupsReceiveVariantSuffixExactlyOnce() {
        assertEquals("course-events.variant.alice", Agent.routedGroup("course-events", "alice"));
        assertEquals("course-events.variant.alice", Agent.routedGroup("course-events.variant.alice", "alice"));
    }

    @Test
    void skippedRecordsAreAcknowledgedAndDoNotLogPerRecord() {
        Agent.enabled = true;
        Agent.unsupported = false;
        Agent.declaredHints = Set.of("alice");
        Acknowledgment acknowledgment = new Acknowledgment();
        ByteArrayOutputStream logs = new ByteArrayOutputStream();
        PrintStream original = System.err;
        try {
            System.setErr(new PrintStream(logs));
            for (int index = 0; index < 2000; index++) {
                assertTrue(Agent.ListenerAdvice.enter(new Record(null), acknowledgment, null));
            }
        } finally {
            System.setErr(original);
        }
        assertEquals(2000, acknowledgment.count);
        assertTrue(logs.toString().lines().count() <= 1);
    }

    @Test
    void listenerFailureIsFailClosedAndAcknowledged() {
        Agent.enabled = true;
        Agent.unsupported = false;
        Agent.declaredHints = Set.of("alice");
        Acknowledgment acknowledgment = new Acknowledgment();
        assertTrue(Agent.ListenerAdvice.enter(new Object(), acknowledgment, null));
        assertTrue(Agent.unsupported);
        assertEquals(1, acknowledgment.count);
    }

    @Test
    void failedProducerInstrumentationSuppressesPublication() {
        Agent.enabled = true;
        Agent.unsupported = false;
        assertTrue(Agent.ProducerAdvice.enter(new Object()));
        assertTrue(Agent.unsupported);
    }

    @Test
    void failedHttpInspectionDisablesRoutingAndRestoresPreviousContext() {
        Agent.enabled = true;
        Agent.unsupported = false;
        Agent.CONTEXT.set("previous");
        Object unreadableRequest = new Object() {
            public String getHeader(String name) { throw new IllegalStateException("inaccessible header"); }
        };
        String previous = Agent.HttpAdvice.enter(unreadableRequest);
        assertTrue(Agent.unsupported);
        assertEquals("previous", Agent.CONTEXT.get());
        Agent.HttpAdvice.exit(previous);
        assertEquals("previous", Agent.CONTEXT.get());
        Agent.CONTEXT.remove();
    }

    @Test
    void failedListenerKeepsOriginalHintForSameThreadDlt() {
        Agent.enabled = true;
        Agent.unsupported = false;
        Agent.declaredHints = Set.of("alice", "bob");
        Agent.ListenerAdvice.enter(new Record("alice"), null, null);
        Agent.ListenerAdvice.exit(null, new IllegalStateException("listener failure"));
        assertEquals("alice", Agent.CONTEXT.get());
        Agent.CONTEXT.remove();
    }

    @Test
    void missingConsumerGroupDisablesRoutingAndWarns() {
        Agent.enabled = true;
        Agent.unsupported = false;
        Agent.listenerObserved = true;
        Agent.identity = "alice";
        Agent.GroupAdvice.enter(new HashMap<>());
        assertTrue(Agent.unsupported);
    }

    public static final class Record {
        private final Headers headers;
        public Record(String hint) { headers = new Headers(hint); }
        public Headers headers() { return headers; }
    }

    public static final class Headers {
        private Header header;
        public Headers(String hint) { header = hint == null ? null : new Header(hint.getBytes()); }
        public Header lastHeader(String name) { return Agent.HEADER.equals(name) ? header : null; }
        public void remove(String name) { if (Agent.HEADER.equals(name)) header = null; }
        public void add(String name, byte[] value) { if (Agent.HEADER.equals(name)) header = new Header(value); }
    }

    public static final class Header {
        private final byte[] value;
        public Header(byte[] value) { this.value = value; }
        public byte[] value() { return value; }
    }

    public static final class Acknowledgment {
        private int count;
        public void acknowledge() { count++; }
    }

    private record OutboxRow(String payload) {}
}
