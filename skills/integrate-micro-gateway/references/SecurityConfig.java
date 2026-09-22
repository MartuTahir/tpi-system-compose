package <BASE_PACKAGE>.config;

import jakarta.servlet.http.HttpServletResponse;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.security.config.annotation.method.configuration.EnableMethodSecurity;
import org.springframework.security.config.annotation.web.builders.HttpSecurity;
import org.springframework.security.config.http.SessionCreationPolicy;
import org.springframework.security.web.SecurityFilterChain;
import org.springframework.security.web.authentication.UsernamePasswordAuthenticationFilter;

/**
 * Stateless, no CSRF/basic/form. Public paths come from `${app.api.public-path}`
 * via @Value, NEVER a literal. 401/403 in application/problem+json with `type`.
 * DEC-08: there is NO `.oauth2ResourceServer(...)`. The JWT is validated by the gateway.
 *
 * Note: lists `publicPath` IN ADDITION to `publicPath + "/**"`. Both AntPathMatcher
 * and PathPattern already match the bare `/api/<seg>/public` with the `/**` pattern
 * (it accepts zero path segments), so the extra matcher is redundant; it is kept as
 * belt-and-braces. users-service has only `publicPath + "/**"` and that is correct:
 * there is NO 401 on the exact path.
 */
@Configuration
@EnableMethodSecurity
public class SecurityConfig {

    @Bean
    SecurityFilterChain chain(HttpSecurity http, GatewayIdentityFilter identityFilter,
            @Value("${app.api.public-path}") String publicPath) throws Exception {
        return http
                .csrf(csrf -> csrf.disable())
                .sessionManagement(s -> s.sessionCreationPolicy(SessionCreationPolicy.STATELESS))
                .httpBasic(b -> b.disable())
                .formLogin(f -> f.disable())
                .addFilterBefore(identityFilter, UsernamePasswordAuthenticationFilter.class)
                .authorizeHttpRequests(a -> a
                        .requestMatchers(publicPath, publicPath + "/**").permitAll()
                        .requestMatchers("/actuator/health/**").permitAll()
                        .requestMatchers("/actuator/prometheus").permitAll()
                        .requestMatchers("/error").permitAll()
                        .anyRequest().authenticated())
                .exceptionHandling(e -> e
                        .authenticationEntryPoint((request, response, ex) -> {
                            response.setStatus(HttpServletResponse.SC_UNAUTHORIZED);
                            response.setContentType("application/problem+json");
                            response.getWriter().write(
                                    "{\"type\":\"https://tpi.utn.frc/errors/not-authenticated\","
                                    + "\"title\":\"Not authenticated\",\"status\":401,"
                                    + "\"detail\":\"The request does not contain validated identity headers.\","
                                    + "\"instance\":\"" + request.getRequestURI() + "\"}");
                        })
                        .accessDeniedHandler((request, response, ex) -> {
                            response.setStatus(HttpServletResponse.SC_FORBIDDEN);
                            response.setContentType("application/problem+json");
                            response.getWriter().write(
                                    "{\"type\":\"https://tpi.utn.frc/errors/access-denied\","
                                    + "\"title\":\"Access denied\",\"status\":403,"
                                    + "\"detail\":\"You do not have permission for this operation.\","
                                    + "\"instance\":\"" + request.getRequestURI() + "\"}");
                        }))
                .build();
    }
}
