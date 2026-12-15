package pl.zrcwaw.chat.processing;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Service;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.server.ResponseStatusException;
import software.amazon.awssdk.core.sync.RequestBody;
import software.amazon.awssdk.services.dynamodb.DynamoDbClient;
import software.amazon.awssdk.services.dynamodb.model.AttributeValue;
import software.amazon.awssdk.services.dynamodb.model.ConditionalCheckFailedException;
import software.amazon.awssdk.services.dynamodb.model.QueryRequest;
import software.amazon.awssdk.services.dynamodb.model.QueryResponse;
import software.amazon.awssdk.services.s3.S3Client;
import software.amazon.awssdk.services.s3.model.NoSuchKeyException;

import java.io.IOException;
import java.io.InputStream;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/**
 * Przyjmowanie plikow do automatycznego przetwarzania (punkt 4) i odczyt ich statusu z DynamoDB (punkt 8).
 *
 * Plik trafia do bucketu wejsciowego pod kluczem  uploads/{userId}/{fileId}.{pdf|jpg|png|csv},
 * a jego opis i status - do tabeli DynamoDB (klucz: userId + fileId).
 * Kolejnosc: wpis UPLOADING -> zapis do S3 -> zmiana na UPLOADED tylko, jesli nikt jeszcze statusu nie zmienil
 * (przetwarzanie uruchamiane zdarzeniem z S3 moze wystartowac szybciej niz konczy sie ta metoda).
 */
@Service
@ConditionalOnProperty(name = "app.processing.enabled", havingValue = "true")
public class DocumentService {

    public static final String STATUS_UPLOADING = "UPLOADING";
    public static final String STATUS_UPLOADED = "UPLOADED";

    private final S3Client s3;
    private final DynamoDbClient dynamo;
    private final String inputBucket;
    private final String resultsBucket;
    private final String table;
    private final long maxSize;

    public DocumentService(S3Client processingS3Client, DynamoDbClient dynamo,
                           @Value("${app.processing.input-bucket}") String inputBucket,
                           @Value("${app.processing.results-bucket}") String resultsBucket,
                           @Value("${app.processing.table}") String table,
                           @Value("${app.processing.max-size-bytes}") long maxSize) {
        if (inputBucket.isBlank() || resultsBucket.isBlank() || table.isBlank()) {
            throw new IllegalStateException("PROCESSING_ENABLED=true requires PROCESSING_INPUT_BUCKET, PROCESSING_RESULTS_BUCKET and PROCESSING_TABLE");
        }
        this.s3 = processingS3Client;
        this.dynamo = dynamo;
        this.inputBucket = inputBucket;
        this.resultsBucket = resultsBucket;
        this.table = table;
        this.maxSize = maxSize;
    }

    public DocumentDto upload(String userId, String userEmail, MultipartFile file) throws IOException {
        if (file.isEmpty()) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "Plik jest pusty");
        }
        if (file.getSize() > maxSize) {
            throw new ResponseStatusException(HttpStatus.PAYLOAD_TOO_LARGE, "Maksymalny rozmiar pliku to 10 MB");
        }
        String originalName = file.getOriginalFilename() == null ? "plik" : file.getOriginalFilename();
        DocumentType type = DocumentType.fromFileName(originalName)
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.UNSUPPORTED_MEDIA_TYPE,
                        "Obslugiwane typy plikow: PDF, JPG, PNG, CSV"));
        byte[] head = new byte[1024];
        int headLength;
        try (InputStream in = file.getInputStream()) {
            headLength = in.readNBytes(head, 0, head.length);
        }
        if (!type.matchesContent(java.util.Arrays.copyOf(head, headLength))) {
            throw new ResponseStatusException(HttpStatus.UNSUPPORTED_MEDIA_TYPE,
                    "Zawartosc pliku nie odpowiada rozszerzeniu ." + type.extension());
        }

        String fileId = UUID.randomUUID().toString();
        String key = "uploads/" + userId + "/" + fileId + "." + type.extension();
        String now = Instant.now().toString();

        Map<String, AttributeValue> item = new HashMap<>();
        item.put("userId", str(userId));
        item.put("fileId", str(fileId));
        item.put("userEmail", str(userEmail));
        item.put("fileName", str(originalName));
        item.put("fileType", str(type.name()));
        item.put("contentType", str(type.contentType()));
        item.put("sizeBytes", AttributeValue.fromN(Long.toString(file.getSize())));
        item.put("inputBucket", str(inputBucket));
        item.put("inputKey", str(key));
        item.put("status", str(STATUS_UPLOADING));
        item.put("createdAt", str(now));
        item.put("updatedAt", str(now));
        dynamo.putItem(r -> r.tableName(table).item(item));

        try (InputStream in = file.getInputStream()) {
            s3.putObject(r -> r.bucket(inputBucket).key(key)
                            .contentType(type.contentType())
                            .contentLength(file.getSize())
                            .metadata(Map.of(
                                    "user-id", userId,
                                    "file-id", fileId,
                                    "original-name", URLEncoder.encode(originalName, StandardCharsets.UTF_8))),
                    RequestBody.fromInputStream(in, file.getSize()));
        } catch (RuntimeException e) {
            dynamo.deleteItem(r -> r.tableName(table).key(key(userId, fileId)));
            throw new ResponseStatusException(HttpStatus.BAD_GATEWAY, "Zapis pliku do S3 nie powiodl sie", e);
        }

        try {
            dynamo.updateItem(r -> r.tableName(table).key(key(userId, fileId))
                    .updateExpression("SET #s = :uploaded, updatedAt = :now")
                    .conditionExpression("#s = :uploading")
                    .expressionAttributeNames(Map.of("#s", "status"))
                    .expressionAttributeValues(Map.of(
                            ":uploaded", str(STATUS_UPLOADED),
                            ":uploading", str(STATUS_UPLOADING),
                            ":now", str(Instant.now().toString()))));
        } catch (ConditionalCheckFailedException ignored) {
            // przetwarzanie juz zmienilo status - jego wpis jest nowszy, zostawiamy go
        }
        return get(userId, fileId);
    }

    public List<DocumentDto> list(String userId) {
        List<DocumentDto> result = new ArrayList<>();
        Map<String, AttributeValue> start = null;
        do {
            Map<String, AttributeValue> exclusiveStart = start;
            QueryResponse page = dynamo.query(QueryRequest.builder()
                    .tableName(table)
                    .keyConditionExpression("userId = :u")
                    .expressionAttributeValues(Map.of(":u", str(userId)))
                    .exclusiveStartKey(exclusiveStart)
                    .build());
            page.items().forEach(i -> result.add(DocumentDto.from(i)));
            start = page.hasLastEvaluatedKey() && !page.lastEvaluatedKey().isEmpty() ? page.lastEvaluatedKey() : null;
        } while (start != null);
        result.sort(Comparator.comparing(DocumentDto::createdAt, Comparator.nullsFirst(Comparator.<String>reverseOrder())));
        return result;
    }

    public DocumentDto get(String userId, String fileId) {
        return DocumentDto.from(item(userId, fileId));
    }

    /** Wynik przetwarzania (JSON z bucketu wynikowego) - dostepny po zakonczeniu przetwarzania (etap 4). */
    public String result(String userId, String fileId) {
        Map<String, AttributeValue> item = item(userId, fileId);
        AttributeValue resultKey = item.get("resultKey");
        if (resultKey == null) {
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Wynik przetwarzania nie jest jeszcze dostepny");
        }
        try {
            return s3.getObjectAsBytes(r -> r.bucket(resultsBucket).key(resultKey.s())).asUtf8String();
        } catch (NoSuchKeyException e) {
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Brak pliku z wynikiem w S3");
        }
    }

    private Map<String, AttributeValue> item(String userId, String fileId) {
        Map<String, AttributeValue> item = dynamo.getItem(r -> r.tableName(table).key(key(userId, fileId))).item();
        if (item == null || item.isEmpty()) {
            throw new ResponseStatusException(HttpStatus.NOT_FOUND, "Nie ma takiego pliku");
        }
        return item;
    }

    private static Map<String, AttributeValue> key(String userId, String fileId) {
        return Map.of("userId", str(userId), "fileId", str(fileId));
    }

    private static AttributeValue str(String value) {
        return AttributeValue.fromS(value);
    }
}
