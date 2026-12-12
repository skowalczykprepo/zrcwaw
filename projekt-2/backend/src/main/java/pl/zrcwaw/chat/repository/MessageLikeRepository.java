package pl.zrcwaw.chat.repository;

import org.springframework.data.jpa.repository.JpaRepository;
import pl.zrcwaw.chat.model.MessageLike;

import java.util.Collection;
import java.util.List;
import java.util.Optional;

public interface MessageLikeRepository extends JpaRepository<MessageLike, Long> {

    Optional<MessageLike> findByMessageIdAndUsername(Long messageId, String username);

    List<MessageLike> findByUsernameAndMessageIdIn(String username, Collection<Long> messageIds);

    long countByMessageId(Long messageId);
}
