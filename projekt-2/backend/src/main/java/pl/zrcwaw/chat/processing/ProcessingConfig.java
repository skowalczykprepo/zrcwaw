package pl.zrcwaw.chat.processing;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.dynamodb.DynamoDbClient;
import software.amazon.awssdk.services.dynamodb.DynamoDbClientBuilder;
import software.amazon.awssdk.services.s3.S3Client;
import software.amazon.awssdk.services.s3.S3ClientBuilder;

import java.net.URI;

/**
 * Klienci AWS dla plikow do przetwarzania. Poswiadczenia: domyslny lancuch AWS SDK
 * (w AWS - rola instancji EC2 LabRole; lokalnie - zmienne AWS_ACCESS_KEY_ID/AWS_SECRET_ACCESS_KEY z docker-compose).
 */
@Configuration
@ConditionalOnProperty(name = "app.processing.enabled", havingValue = "true")
public class ProcessingConfig {

    @Bean
    public S3Client processingS3Client(@Value("${app.processing.region}") String region,
                                       @Value("${app.processing.s3-endpoint:}") String endpoint) {
        S3ClientBuilder builder = S3Client.builder().region(Region.of(region));
        if (!endpoint.isBlank()) {
            builder.endpointOverride(URI.create(endpoint)).forcePathStyle(true);
        }
        return builder.build();
    }

    @Bean
    public DynamoDbClient dynamoDbClient(@Value("${app.processing.region}") String region,
                                         @Value("${app.processing.dynamodb-endpoint:}") String endpoint) {
        DynamoDbClientBuilder builder = DynamoDbClient.builder().region(Region.of(region));
        if (!endpoint.isBlank()) {
            builder.endpointOverride(URI.create(endpoint));
        }
        return builder.build();
    }
}
