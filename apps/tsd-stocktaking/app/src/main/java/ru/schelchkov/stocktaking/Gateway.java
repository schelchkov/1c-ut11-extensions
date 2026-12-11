package ru.schelchkov.stocktaking;

import org.json.JSONArray;
import org.json.JSONObject;

/** A versioned application contract, not names of 1C objects or methods. */
interface Gateway {
    JSONObject state() throws Exception;
    JSONObject open(String itemId) throws Exception;
    JSONObject scan(String contextId, String barcode, boolean bindUnknown) throws Exception;
    JSONObject confirmWithoutBarcode(String contextId) throws Exception;
    JSONObject mutate(String kind, JSONObject request) throws Exception;
    JSONArray catalog(int after, int limit) throws Exception;
    JSONObject deferred(int after) throws Exception;
    byte[] photo(String key) throws Exception;
    String report(String dayId) throws Exception;
    String profile();
    boolean demo();
}
