package pl.zrcwaw.chat.config;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.web.cors.CorsConfiguration;
import org.springframework.web.cors.CorsConfigurationSource;
import org.springframework.web.cors.UrlBasedCorsConfigurationSource;

import java.util.Arrays;
import java.util.List;

/**
 * CORS: frontend dziala pod innym adresem niz backend (lokalnie :3000 vs :8080, w chmurze dwa rozne ALB),
 * wiec przegladarka wymaga jawnej zgody backendu na zadania z adresu frontendu.
 * Zdefiniowane jako bean CorsConfigurationSource, bo z tego korzysta filtr CORS w Spring Security.
 */
@Configuration
public class WebConfig {

    private final List<String> allowedOrigins;

    public WebConfig(@Value("${app.cors.allowed-origins}") String allowedOrigins) {
        this.allowedOrigins = Arrays.asList(allowedOrigins.split("\\s*,\\s*"));
    }

    @Bean
    public CorsConfigurationSource corsConfigurationSource() {
        CorsConfiguration config = new CorsConfiguration();
        config.setAllowedOrigins(allowedOrigins);
        config.setAllowedMethods(List.of("GET", "POST", "PUT", "DELETE", "OPTIONS"));
        config.setAllowedHeaders(List.of("*"));
        // powod odrzucenia tokenu (np. zly issuer) Spring wpisuje w WWW-Authenticate; frontend pokaze go zamiast ogolnego "401"
        config.setExposedHeaders(List.of("WWW-Authenticate", InstanceIdFilter.HEADER));
        config.setMaxAge(3600L);

        UrlBasedCorsConfigurationSource source = new UrlBasedCorsConfigurationSource();
        source.registerCorsConfiguration("/**", config);
        return source;
    }
}
