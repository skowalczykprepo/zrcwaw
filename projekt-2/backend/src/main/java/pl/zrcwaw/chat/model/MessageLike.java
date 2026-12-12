package pl.zrcwaw.chat.model;

import jakarta.persistence.*;

import java.time.Instant;

/**
 * Polubienie wiadomosci przez konkretnego uzytkownika.
 * Unikalny indeks (message_id, username) gwarantuje na poziomie bazy, ze jeden uzytkownik
 * moze polubic dana wiadomosc tylko raz - nawet przy dwoch rownoleglych zadaniach.
 */
@Entity
@Table(name = "message_likes",
        uniqueConstraints = @UniqueConstraint(name = "uk_message_like_user", columnNames = {"message_id", "username"}))
public class MessageLike {

    @Id
    @GeneratedValue(strategy = GenerationType.IDENTITY)
    private Long id;

    @Column(name = "message_id", nullable = false)
    private Long messageId;

    @Column(nullable = false, length = 320)
    private String username;

    @Column(nullable = false)
    private Instant createdAt;

    protected MessageLike() {
    }

    public MessageLike(Long messageId, String username) {
        this.messageId = messageId;
        this.username = username;
        this.createdAt = Instant.now();
    }

    public Long getId() {
        return id;
    }

    public Long getMessageId() {
        return messageId;
    }

    public String getUsername() {
        return username;
    }

    public Instant getCreatedAt() {
        return createdAt;
    }
}
