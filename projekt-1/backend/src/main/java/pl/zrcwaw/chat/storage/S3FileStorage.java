package pl.zrcwaw.chat.storage;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.core.io.InputStreamResource;
import org.springframework.core.io.Resource;
import org.springframework.stereotype.Component;
import software.amazon.awssdk.core.sync.RequestBody;
import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.s3.S3Client;
import software.amazon.awssdk.services.s3.S3ClientBuilder;
import software.amazon.awssdk.services.s3.model.GetObjectRequest;
import software.amazon.awssdk.services.s3.model.NoSuchKeyException;
import software.amazon.awssdk.services.s3.model.PutObjectRequest;

import java.io.IOException;
import java.io.InputStream;
import java.net.URI;

/**
 * Pliki w S3 (punkt 7). Wlaczany przez FILE_STORAGE_TYPE=s3.
 * Poswiadczenia: domyslny lancuch AWS SDK - na Fargate rola zadania (LabRole), lokalnie zmienne
 * AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY (docker-compose -> MinIO) albo ~/.aws/credentials.
 * Kazdy zapis wyzwala Lambde (18-lambda.tf) przez notyfikacje S3 ObjectCreated.
 */
@Component
@ConditionalOnProperty(name = "app.storage.type", havingValue = "s3")
public class S3FileStorage implements FileStorage {

    private final S3Client s3;
    private final String bucket;

    public S3FileStorage(@Value("${app.storage.s3.bucket}") String bucket,
                         @Value("${app.storage.s3.region}") String region,
                         @Value("${app.storage.s3.endpoint:}") String endpoint) {
        if (bucket == null || bucket.isBlank()) {
            throw new IllegalStateException("AWS_S3_BUCKET must be set when FILE_STORAGE_TYPE=s3");
        }
        this.bucket = bucket;

        S3ClientBuilder builder = S3Client.builder().region(Region.of(region));
        if (endpoint != null && !endpoint.isBlank()) {
            // Lokalny serwer zgodny z S3 (MinIO): wlasny adres + adresowanie "path-style" (http://host/bucket/key
            // zamiast http://bucket.host/key, ktorego lokalny DNS nie obsluzy).
            builder.endpointOverride(URI.create(endpoint)).forcePathStyle(true);
        }
        this.s3 = builder.build();
    }

    @Override
    public void store(String key, InputStream content, long size, String contentType) throws IOException {
        PutObjectRequest request = PutObjectRequest.builder()
                .bucket(bucket)
                .key(key)
                .contentType(contentType)
                .contentLength(size)
                .build();
        s3.putObject(request, RequestBody.fromInputStream(content, size));
    }

    @Override
    public Resource load(String key) throws IOException {
        try {
            GetObjectRequest request = GetObjectRequest.builder().bucket(bucket).key(key).build();
            return new InputStreamResource(s3.getObject(request));
        } catch (NoSuchKeyException e) {
            throw new IOException("File not found in S3: " + key, e);
        }
    }
}
