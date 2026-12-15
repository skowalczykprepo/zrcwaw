package pl.zrcwaw.chat.security;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.http.HttpStatus;
import org.springframework.security.core.Authentication;
import org.springframework.security.core.context.SecurityContextHolder;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.server.resource.authentication.JwtAuthenticationToken;
import org.springframework.stereotype.Service;
import org.springframework.web.server.ResponseStatusException;

import java.util.Optional;

/**
 * Jedno miejsce, ktore odpowiada na pytanie "kto wykonuje to zadanie?".
 *  - tryb cognito: z claimow zweryfikowanego tokenu JWT (e-mail uzytkownika),
 *  - tryb none:    z naglowka X-Username ustawianego przez frontend.
 * Kontrolery nie wiedza, ktory tryb jest aktywny.
 */
@Service
public class CurrentUserService {

    public static final String USERNAME_HEADER = "X-Username";

    public Optional<String> resolveUsername(HttpServletRequest request) {
        Authentication auth = SecurityContextHolder.getContext().getAuthentication();
        if (auth instanceof JwtAuthenticationToken jwtAuth) {
            return Optional.of(usernameFromToken(jwtAuth.getToken()));
        }
        String header = request.getHeader(USERNAME_HEADER);
        if (header == null || header.isBlank()) {
            return Optional.empty();
        }
        return Optional.of(header.trim());
    }

    public String requireUsername(HttpServletRequest request) {
        return resolveUsername(request)
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.BAD_REQUEST, "missing user identity (X-Username header)"));
    }

    /**
     * Staly identyfikator uzytkownika (klucz w DynamoDB, fragment klucza S3).
     * Tryb cognito: claim "sub" (UUID z Cognito - nie ujawnia e-maila w nazwach obiektow i logach);
     * tryb none: nick z naglowka X-Username.
     */
    public String requireUserId(HttpServletRequest request) {
        Authentication auth = SecurityContextHolder.getContext().getAuthentication();
        if (auth instanceof JwtAuthenticationToken jwtAuth && jwtAuth.getToken().getSubject() != null) {
            return jwtAuth.getToken().getSubject();
        }
        return requireUsername(request);
    }

    private static String usernameFromToken(Jwt jwt) {
        String email = jwt.getClaimAsString("email");          // ID token
        if (email != null && !email.isBlank()) {
            return email;
        }
        String username = jwt.getClaimAsString("cognito:username");
        if (username != null && !username.isBlank()) {
            return username;
        }
        return jwt.getSubject();                                // access token: tylko sub
    }
}
