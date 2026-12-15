package pl.zrcwaw.chat.processing;

import software.amazon.awssdk.services.dynamodb.model.AttributeValue;

import java.util.Map;

/** Plik do przetwarzania widziany przez frontend (bez wewnetrznych nazw bucketow i kluczy). */
public record DocumentDto(String id, String name, String type, long size, String status,
                          String createdAt, String updatedAt, boolean hasResult, String error) {

    static DocumentDto from(Map<String, AttributeValue> item) {
        return new DocumentDto(
                s(item, "fileId"),
                s(item, "fileName"),
                s(item, "fileType"),
                item.containsKey("sizeBytes") ? Long.parseLong(item.get("sizeBytes").n()) : 0,
                s(item, "status"),
                s(item, "createdAt"),
                s(item, "updatedAt"),
                item.containsKey("resultKey"),
                s(item, "error"));
    }

    private static String s(Map<String, AttributeValue> item, String key) {
        AttributeValue v = item.get(key);
        return v == null ? null : v.s();
    }
}
