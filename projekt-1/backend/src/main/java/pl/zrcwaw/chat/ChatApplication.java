package pl.zrcwaw.chat;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.autoconfigure.security.servlet.UserDetailsServiceAutoConfiguration;

// UserDetailsServiceAutoConfiguration wylaczone: nie mamy lokalnych kont (uzytkownicy sa w Cognito),
// a bez tego Spring generowalby przy starcie losowe haslo "user" i straszyl nim w logach.
@SpringBootApplication(exclude = UserDetailsServiceAutoConfiguration.class)
public class ChatApplication {

    public static void main(String[] args) {
        SpringApplication.run(ChatApplication.class, args);
    }
}
