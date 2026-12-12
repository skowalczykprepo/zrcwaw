package pl.zrcwaw.chat.web.dto;

import pl.zrcwaw.chat.model.Message;

import java.time.Instant;

public record MessageDto(Long id, String username, String content, String fileId, int likes, boolean likedByMe,
                         Instant createdAt) {

    public static MessageDto from(Message m, boolean likedByMe) {
        return new MessageDto(m.getId(), m.getUsername(), m.getContent(), m.getFileId(), m.getLikes(), likedByMe,
                m.getCreatedAt());
    }
}
