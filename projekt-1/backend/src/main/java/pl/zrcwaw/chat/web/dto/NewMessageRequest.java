package pl.zrcwaw.chat.web.dto;

/** Autor NIE jest czescia zadania - backend bierze go z tokenu JWT / naglowka (CurrentUserService). */
public record NewMessageRequest(String content, String fileId) {
}
