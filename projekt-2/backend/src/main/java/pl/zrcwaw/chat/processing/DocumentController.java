package pl.zrcwaw.chat.processing;

import jakarta.servlet.http.HttpServletRequest;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.PathVariable;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.multipart.MultipartFile;
import org.springframework.web.server.ResponseStatusException;
import pl.zrcwaw.chat.security.CurrentUserService;

import java.io.IOException;
import java.net.URI;
import java.util.List;

/**
 * Pliki do automatycznego przetwarzania - kazdy uzytkownik widzi wylacznie swoje pliki.
 *   POST /api/documents               - wyslanie pliku PDF/JPG/PNG/CSV (multipart, pole "file")
 *   GET  /api/documents               - lista moich plikow ze statusem
 *   GET  /api/documents/{id}          - jeden plik
 *   GET  /api/documents/{id}/result   - wynik przetwarzania (JSON)
 */
@RestController
@RequestMapping("/api/documents")
public class DocumentController {

    private final ObjectProvider<DocumentService> documents;
    private final CurrentUserService users;

    public DocumentController(ObjectProvider<DocumentService> documents, CurrentUserService users) {
        this.documents = documents;
        this.users = users;
    }

    @PostMapping(consumes = MediaType.MULTIPART_FORM_DATA_VALUE)
    public ResponseEntity<DocumentDto> upload(@RequestParam("file") MultipartFile file, HttpServletRequest request) throws IOException {
        DocumentDto created = service().upload(users.requireUserId(request), users.requireUsername(request), file);
        return ResponseEntity.created(URI.create("/api/documents/" + created.id())).body(created);
    }

    @GetMapping
    public List<DocumentDto> list(HttpServletRequest request) {
        return service().list(users.requireUserId(request));
    }

    @GetMapping("/{id}")
    public DocumentDto get(@PathVariable String id, HttpServletRequest request) {
        return service().get(users.requireUserId(request), id);
    }

    @GetMapping(value = "/{id}/result", produces = MediaType.APPLICATION_JSON_VALUE)
    public String result(@PathVariable String id, HttpServletRequest request) {
        return service().result(users.requireUserId(request), id);
    }

    private DocumentService service() {
        DocumentService service = documents.getIfAvailable();
        if (service == null) {
            throw new ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "Przetwarzanie plikow jest wylaczone (PROCESSING_ENABLED=false)");
        }
        return service;
    }
}
