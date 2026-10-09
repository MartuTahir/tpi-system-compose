package org.tpi.variant;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import java.io.ByteArrayOutputStream;
import java.io.PrintStream;
import java.util.HashMap;
import java.util.Set;
import org.junit.jupiter.api.Test;

class AgentTest {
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
        assertEquals(null, Agent.CONTEXT.get());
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
}
