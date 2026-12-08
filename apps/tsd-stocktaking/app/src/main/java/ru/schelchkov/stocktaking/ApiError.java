package ru.schelchkov.stocktaking;

final class ApiError extends Exception {
    final String code;
    final boolean definitelyRejected;
    ApiError(String code, String message, boolean definitelyRejected) {
        super(message); this.code = code; this.definitelyRejected = definitelyRejected;
    }
    static ApiError conflict(String message) { return new ApiError("CONFLICT", message, true); }
}
