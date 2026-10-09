package org.tpi.variant;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import java.util.Set;
import org.junit.jupiter.api.Test;

class AgentTest {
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
}
