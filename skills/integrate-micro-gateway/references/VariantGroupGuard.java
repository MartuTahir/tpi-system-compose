package <BASE_PACKAGE>.config;

import org.springframework.core.env.Environment;
import org.springframework.stereotype.Component;

/**
 * Fails the startup of a backend variant that would join the stable Kafka consumer group: with the same
 * group id, a variant steals messages from the stable instance. {@code up.sh} exports
 * {@code APP_VARIANT_GROUP_SUFFIX} (for example {@code .ramiro}) only for a variant; the consumer group
 * id must end with it.
 */
@Component
class VariantGroupGuard {

    VariantGroupGuard(Environment environment) {
        String suffix = environment.getProperty("APP_VARIANT_GROUP_SUFFIX", "");
        String group = environment.getProperty("spring.kafka.consumer.group-id");
        if (!suffix.isBlank() && group != null && !group.endsWith(suffix)) {
            throw new IllegalStateException("This is a variant (APP_VARIANT_GROUP_SUFFIX=" + suffix
                    + ") but spring.kafka.consumer.group-id='" + group + "' does not end with it: "
                    + "the variant would join the stable consumer group");
        }
    }
}
