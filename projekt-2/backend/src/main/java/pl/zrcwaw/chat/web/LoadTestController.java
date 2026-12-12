package pl.zrcwaw.chat.web;

import org.springframework.beans.factory.annotation.Value;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

/**
 * Endpoint testowy do weryfikacji automatycznego skalowania (Auto Scaling Group backendu).
 * POST /api/test/cpu-load?seconds=300 obciaza wszystkie rdzenie instancji, ktora obsluzyla zadanie,
 * przez podany czas (max 10 min). Wymaga zalogowania, jak kazdy endpoint /api/**.
 */
@RestController
@RequestMapping("/api/test")
public class LoadTestController {

    private static final int MAX_SECONDS = 600;

    private static volatile double sink;

    private final String instanceId;

    public LoadTestController(@Value("${app.instance-id}") String instanceId) {
        this.instanceId = instanceId;
    }

    @PostMapping("/cpu-load")
    public Map<String, Object> cpuLoad(@RequestParam(defaultValue = "300") int seconds) {
        int duration = Math.max(1, Math.min(seconds, MAX_SECONDS));
        int threads = Runtime.getRuntime().availableProcessors();
        long end = System.nanoTime() + duration * 1_000_000_000L;
        for (int i = 0; i < threads; i++) {
            Thread worker = new Thread(() -> {
                double x = 0;
                while (System.nanoTime() < end) {
                    x += Math.sqrt(x + 1);
                }
                sink = x;
            }, "cpu-load-" + i);
            worker.setDaemon(true);
            worker.start();
        }
        return Map.of("instanceId", instanceId, "threads", threads, "seconds", duration);
    }
}
