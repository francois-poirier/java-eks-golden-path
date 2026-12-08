package demo;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.http.HttpStatus;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestParam;
import org.springframework.web.bind.annotation.RestController;
import org.springframework.web.server.ResponseStatusException;

/**
 * Sample service for the golden path smoke test. It has no telemetry code and no
 * credentials: the chart configures the datasource and Kafka through the environment.
 * Fault injection for SLO drills (make slo-drill): ?fail=http answers 500,
 * ?fail=event sends an event the consumer fails to process.
 */
@SpringBootApplication
@RestController
public class App {
  private static final Logger log = LoggerFactory.getLogger(App.class);
  private final JdbcTemplate jdbc;
  private final KafkaTemplate<String, String> kafka;

  public App(JdbcTemplate jdbc, KafkaTemplate<String, String> kafka) {
    this.jdbc = jdbc;
    this.kafka = kafka;
  }

  @GetMapping("/order")
  public String order(@RequestParam(required = false) String fail) {
    String now = jdbc.queryForObject("SELECT now()::text", String.class);
    if ("http".equals(fail)) {
      throw new ResponseStatusException(HttpStatus.INTERNAL_SERVER_ERROR, "simulated failure");
    }
    // Wait for the broker's acknowledgement: a lost send must fail the request.
    kafka.sendDefault("order " + now + ("event".equals(fail) ? " FAIL" : "")).join();
    log.info("order processed at {}", now);
    return "ok " + now;
  }

  public static void main(String[] args) {
    SpringApplication.run(App.class, args);
  }
}
