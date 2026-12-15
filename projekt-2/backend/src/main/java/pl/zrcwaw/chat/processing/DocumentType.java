package pl.zrcwaw.chat.processing;

import java.util.Arrays;
import java.util.Locale;
import java.util.Optional;

/**
 * Obslugiwane typy plikow. Rozszerzenie w kluczu S3 jest zawsze znormalizowane (.pdf, .jpg, .png, .csv) -
 * na nim opieraja sie reguly EventBridge kierujace plik do wlasciwego przetwarzania.
 */
public enum DocumentType {
    PDF("pdf", "application/pdf"),
    JPG("jpg", "image/jpeg"),
    PNG("png", "image/png"),
    CSV("csv", "text/csv");

    private final String extension;
    private final String contentType;

    DocumentType(String extension, String contentType) {
        this.extension = extension;
        this.contentType = contentType;
    }

    public String extension() {
        return extension;
    }

    public String contentType() {
        return contentType;
    }

    public static Optional<DocumentType> fromFileName(String name) {
        if (name == null || !name.contains(".")) {
            return Optional.empty();
        }
        String ext = name.substring(name.lastIndexOf('.') + 1).toLowerCase(Locale.ROOT);
        if (ext.equals("jpeg")) {
            ext = "jpg";
        }
        String finalExt = ext;
        return Arrays.stream(values()).filter(t -> t.extension.equals(finalExt)).findFirst();
    }

    /** Sprawdza poczatek pliku ("magic bytes"), zeby np. plik .exe przemianowany na .pdf nie trafil do przetwarzania. */
    public boolean matchesContent(byte[] head) {
        return switch (this) {
            case PDF -> startsWith(head, new byte[]{'%', 'P', 'D', 'F'});
            case PNG -> startsWith(head, new byte[]{(byte) 0x89, 'P', 'N', 'G'});
            case JPG -> startsWith(head, new byte[]{(byte) 0xFF, (byte) 0xD8, (byte) 0xFF});
            case CSV -> isText(head);
        };
    }

    private static boolean startsWith(byte[] data, byte[] prefix) {
        if (data.length < prefix.length) {
            return false;
        }
        for (int i = 0; i < prefix.length; i++) {
            if (data[i] != prefix[i]) {
                return false;
            }
        }
        return true;
    }

    private static boolean isText(byte[] data) {
        for (byte b : data) {
            if (b == 0) {
                return false;
            }
        }
        return data.length > 0;
    }
}
