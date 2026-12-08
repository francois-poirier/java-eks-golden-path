package demo;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.context.annotation.Bean;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.kafka.listener.DefaultErrorHandler;
import org.springframework.util.backoff.FixedBackOff;

/**
 * Sample Kafka consumer for the golden path, with no telemetry code: the OTel agent
 * continues the producer's trace, and an exception thrown by the listener marks the
 * "process" span as failed, which the events-availability SLO counts.
 */
@SpringBootApplication
public class App {
  private static final Logger log = LoggerFactory.getLogger(App.class);

  @KafkaListener(topics = "${spring.kafka.template.default-topic}")
  void onOrder(String body) {
    if (body.endsWith(" FAIL")) { // fault injection for SLO drills
      throw new IllegalStateException("simulated processing failure: " + body);
    }
    log.info("order shipped: {}", body);
  }

  /** No retries: log the failed record and move on (a real service would use a DLT). */
  @Bean
  DefaultErrorHandler errorHandler() {
    return new DefaultErrorHandler(new FixedBackOff(0, 0));
  }

  public static void main(String[] args) {
    SpringApplication.run(App.class, args);
  }
}
