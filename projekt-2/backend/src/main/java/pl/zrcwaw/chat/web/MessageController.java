package pl.zrcwaw.chat.web;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.format.annotation.DateTimeFormat;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;
import pl.zrcwaw.chat.model.Message;
import pl.zrcwaw.chat.model.MessageLike;
import pl.zrcwaw.chat.repository.MessageLikeRepository;
import pl.zrcwaw.chat.repository.MessageRepository;
import pl.zrcwaw.chat.repository.StoredFileRepository;
import pl.zrcwaw.chat.security.CurrentUserService;
import pl.zrcwaw.chat.web.dto.MessageDto;
import pl.zrcwaw.chat.web.dto.NewMessageRequest;

import java.net.URI;
import java.time.Instant;
import java.util.List;
import java.util.Optional;
import java.util.Set;
import java.util.stream.Collectors;

@RestController
@RequestMapping("/api/messages")
public class MessageController {

    /** Sztuczne opoznienie uzywane do symulacji spadku wydajnosci (punkt 10 - CloudWatch). */
    private static final long SLOW_DELAY_MS = 3000;

    private final MessageRepository messages;
    private final MessageLikeRepository likes;
    private final StoredFileRepository files;
    private final CurrentUserService currentUser;

    public MessageController(MessageRepository messages, MessageLikeRepository likes, StoredFileRepository files,
                             CurrentUserService currentUser) {
        this.messages = messages;
        this.likes = likes;
        this.files = files;
        this.currentUser = currentUser;
    }

    /** GET /api/messages[?slow=true] - wszystkie wiadomosci. */
    @GetMapping
    public List<MessageDto> getAll(@RequestParam(defaultValue = "false") boolean slow, HttpServletRequest request) {
        if (slow) {
            simulateSlowResponse();
        }
        return toDtos(messages.findAllByOrderByCreatedAtAsc(), currentUser.resolveUsername(request));
    }

    /** GET /api/messages/new?after=2026-10-25T12:00:00Z - wiadomosci nowsze niz podany znacznik czasu. */
    @GetMapping("/new")
    public List<MessageDto> getNew(@RequestParam @DateTimeFormat(iso = DateTimeFormat.ISO.DATE_TIME) Instant after,
                                   HttpServletRequest request) {
        return toDtos(messages.findByCreatedAtAfterOrderByCreatedAtAsc(after), currentUser.resolveUsername(request));
    }

    /** POST /api/messages - wyslanie nowej wiadomosci (opcjonalnie z zalacznikiem fileId). Autor z tokenu/naglowka. */
    @PostMapping
    public ResponseEntity<MessageDto> create(@RequestBody NewMessageRequest body, HttpServletRequest request) {
        String username = currentUser.requireUsername(request);
        if (isBlank(body.content())) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "content is required");
        }
        if (body.fileId() != null && !files.existsById(body.fileId())) {
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST, "unknown fileId");
        }
        Message saved = messages.save(new Message(username, body.content().trim(), body.fileId()));
        return ResponseEntity.created(URI.create("/api/messages/" + saved.getId())).body(MessageDto.from(saved, false));
    }

    /**
     * POST /api/messages/{id}/like - przelacznik polubienia: pierwszy raz dodaje, drugi raz cofa.
     * Jeden uzytkownik = max jedno polubienie na wiadomosc (unikalny indeks w message_likes).
     */
    @PostMapping("/{id}/like")
    @Transactional
    public MessageDto toggleLike(@PathVariable Long id, HttpServletRequest request) {
        String username = currentUser.requireUsername(request);
        Message message = messages.findById(id)
                .orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND, "message not found"));

        Optional<MessageLike> existing = likes.findByMessageIdAndUsername(id, username);
        boolean likedNow;
        if (existing.isPresent()) {
            likes.delete(existing.get());
            likedNow = false;
        } else {
            likes.save(new MessageLike(id, username));
            likedNow = true;
        }
        message.setLikes((int) likes.countByMessageId(id));
        return MessageDto.from(messages.save(message), likedNow);
    }

    private List<MessageDto> toDtos(List<Message> list, Optional<String> username) {
        Set<Long> likedIds = username
                .map(u -> likes.findByUsernameAndMessageIdIn(u, list.stream().map(Message::getId).toList()))
                .map(found -> found.stream().map(MessageLike::getMessageId).collect(Collectors.toSet()))
                .orElse(Set.of());
        return list.stream().map(m -> MessageDto.from(m, likedIds.contains(m.getId()))).toList();
    }

    private static void simulateSlowResponse() {
        try {
            Thread.sleep(SLOW_DELAY_MS);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    private static boolean isBlank(String s) {
        return s == null || s.isBlank();
    }
}
