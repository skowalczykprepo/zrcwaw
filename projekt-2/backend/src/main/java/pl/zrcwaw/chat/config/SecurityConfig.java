package pl.zrcwaw.chat.config;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.HttpMethod;
import org.springframework.security.config.Customizer;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.annotation.web.configuration.EnableWebSecurity;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.oauth2.core.DelegatingOAuth2TokenValidator;
import org.springframework.security.oauth2.core.OAuth2Error;
import org.springframework.security.oauth2.core.OAuth2TokenValidator;
import org.springframework.security.oauth2.core.OAuth2TokenValidatorResult;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.security.oauth2.jwt.JwtValidators;
import org.springframework.security.oauth2.jwt.NimbusJwtDecoder;
import org.springframework.security.web.SecurityFilterChain;

/**
 * Dwa tryby (app.auth.mode):
 *  - cognito: kazde zadanie do /api/** musi miec naglowek "Authorization: Bearer <JWT z Cognito>";
 *             token jest weryfikowany lokalnie kluczem publicznym puli (JWKS), bez wolania Cognito.
 *  - none:    wszystko otwarte; tozsamosc uzytkownika z naglowka X-Username (patrz CurrentUserService).
 */
@Configuration
@EnableWebSecurity
public class SecurityConfig {

    // ---------- tryb cognito ----------

    @Bean
    @ConditionalOnProperty(name = "app.auth.mode", havingValue = "cognito")
    public SecurityFilterChain cognitoFilterChain(HttpSecurity http, JwtDecoder jwtDecoder) throws Exception {
        http
                .csrf(csrf -> csrf.disable())                 // API bezstanowe, bez ciasteczek sesji -> CSRF nie dotyczy
                .cors(Customizer.withDefaults())              // uzywa beana CorsConfigurationSource z WebConfig
                .sessionManagement(s -> s.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
                .authorizeHttpRequests(auth -> auth
                        .requestMatchers(HttpMethod.OPTIONS, "/**").permitAll()          // preflight CORS
                        .requestMatchers("/actuator/health", "/actuator/health/**").permitAll()  // health check ALB
                        .requestMatchers(HttpMethod.GET, "/api/files/*").permitAll()     // <img src=...> nie wysyla naglowka Authorization; id pliku = losowy UUID
                        .requestMatchers("/error").permitAll()                           // strona bledu Springa - bez tego np. 404 zamienia sie w 401
                        .anyRequest().authenticated())
                .oauth2ResourceServer(oauth2 -> oauth2.jwt(jwt -> jwt.decoder(jwtDecoder)));
        return http.build();
    }

    @Bean
    @ConditionalOnProperty(name = "app.auth.mode", havingValue = "cognito")
    public JwtDecoder cognitoJwtDecoder(@Value("${app.auth.cognito.issuer-base}") String issuerBase,
                                        @Value("${app.auth.cognito.jwks-base}") String jwksBase,
                                        @Value("${app.auth.cognito.user-pool-id}") String userPoolId,
                                        @Value("${app.auth.cognito.client-id}") String clientId) {
        if (userPoolId.isBlank() || clientId.isBlank()) {
            throw new IllegalStateException("AUTH_MODE=cognito requires COGNITO_USER_POOL_ID and COGNITO_CLIENT_ID");
        }
        String issuer = stripSlash(issuerBase) + "/" + userPoolId;
        String jwksUri = stripSlash(jwksBase) + "/" + userPoolId + "/.well-known/jwks.json";

        // Klucze publiczne puli; Spring pobiera je raz i cache'uje, potem weryfikuje podpisy lokalnie.
        NimbusJwtDecoder decoder = NimbusJwtDecoder.withJwkSetUri(jwksUri).build();

        // Domyslna walidacja (podpis, exp, issuer) + sprawdzenie, ze token zostal wydany dla NASZEGO klienta aplikacji.
        OAuth2TokenValidator<Jwt> issuerValidator = JwtValidators.createDefaultWithIssuer(issuer);
        OAuth2TokenValidator<Jwt> audienceValidator = token -> {
            boolean idToken = token.getAudience() != null && token.getAudience().contains(clientId);
            boolean accessToken = clientId.equals(token.getClaimAsString("client_id"));
            return idToken || accessToken
                    ? OAuth2TokenValidatorResult.success()
                    : OAuth2TokenValidatorResult.failure(new OAuth2Error("invalid_token", "token not issued for this client", null));
        };
        decoder.setJwtValidator(new DelegatingOAuth2TokenValidator<>(issuerValidator, audienceValidator));
        return decoder;
    }

    private static String stripSlash(String url) {
        return url.endsWith("/") ? url.substring(0, url.length() - 1) : url;
    }

    // ---------- tryb none (domyslny) ----------

    @Bean
    @ConditionalOnProperty(name = "app.auth.mode", havingValue = "none", matchIfMissing = true)
    public SecurityFilterChain openFilterChain(HttpSecurity http) throws Exception {
        http
                .csrf(csrf -> csrf.disable())
                .cors(Customizer.withDefaults())
                .sessionManagement(s -> s.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
                .authorizeHttpRequests(auth -> auth.anyRequest().permitAll());
        return http.build();
    }
}
