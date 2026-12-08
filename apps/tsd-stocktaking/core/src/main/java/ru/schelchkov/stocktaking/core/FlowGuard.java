package ru.schelchkov.stocktaking.core;

/** Binds every asynchronous answer to one screen and one operation. */
public final class FlowGuard {
    public enum Phase { EMPTY, SCAN, VALIDATING, READY, SAVING }
    public static final class Ticket {
        public final long generation, operation;
        public final String itemId;
        private Ticket(long generation, long operation, String itemId) {
            this.generation = generation; this.operation = operation; this.itemId = itemId;
        }
    }
    private long generation, operation;
    private String itemId = "", proof = "";
    private Phase phase = Phase.EMPTY;

    public void show(String id) {
        generation++; operation++; itemId = id; proof = ""; phase = Phase.SCAN;
    }
    public void clear() {
        generation++; operation++; itemId = ""; proof = ""; phase = Phase.EMPTY;
    }
    public Ticket scan() {
        if (phase != Phase.SCAN && phase != Phase.READY)
            throw new IllegalStateException("Дождитесь завершения операции");
        proof = ""; phase = Phase.VALIDATING;
        return ticket();
    }
    public boolean allow(Ticket ticket, String validationId) {
        if (!matches(ticket) || phase != Phase.VALIDATING) return false;
        if (validationId == null || validationId.isEmpty()) throw new IllegalArgumentException("Нет подтверждения сканирования");
        proof = validationId; phase = Phase.READY; return true;
    }
    public boolean deny(Ticket ticket) {
        if (!matches(ticket) || phase != Phase.VALIDATING) return false;
        proof = ""; phase = Phase.SCAN; return true;
    }
    public Ticket save() {
        if (phase != Phase.READY || proof.isEmpty())
            throw new IllegalStateException("Сначала отсканируйте текущий товар");
        phase = Phase.SAVING; return ticket();
    }
    public boolean saveFailed(Ticket ticket) {
        if (!matches(ticket) || phase != Phase.SAVING) return false;
        proof = ""; phase = Phase.SCAN; return true;
    }
    public boolean matches(Ticket ticket) {
        return ticket != null && generation == ticket.generation && operation == ticket.operation && itemId.equals(ticket.itemId);
    }
    public Phase phase() { return phase; }
    public String proof() { return proof; }
    private Ticket ticket() { return new Ticket(generation, ++operation, itemId); }
}
