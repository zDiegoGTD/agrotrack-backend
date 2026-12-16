package cl.agrotrack.gateway;

import java.time.Duration;
import java.util.List;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.HttpMethod;
import org.springframework.security.config.Customizer;
import org.springframework.security.config.annotation.web.reactive.EnableWebFluxSecurity;
import org.springframework.security.config.web.server.ServerHttpSecurity;
import org.springframework.security.web.server.SecurityWebFilterChain;
import org.springframework.web.cors.CorsConfiguration;
import org.springframework.web.cors.reactive.CorsConfigurationSource;
import org.springframework.web.cors.reactive.UrlBasedCorsConfigurationSource;

/**
 * Authorizer JWT. Spring valida la firma (JWKS de Azure o clave local), la
 * vigencia (exp/nbf), el issuer y la audiencia segun
 * spring.security.oauth2.resourceserver.jwt.*; aqui se exige ademas el scope.
 *
 * Respuestas: sin token o token invalido -> 401; token valido sin scope -> 403;
 * ruta no declarada -> 404; todo bien -> lo que responda el BFF (200...).
 */
@Configuration
@EnableWebFluxSecurity
public class SeguridadConfig {

    @Bean
    SecurityWebFilterChain cadena(ServerHttpSecurity http, GatewayProperties props) {
        return http
                .csrf(ServerHttpSecurity.CsrfSpec::disable)
                .cors(Customizer.withDefaults())
                .authorizeExchange(a -> a
                        .pathMatchers(HttpMethod.OPTIONS, "/**").permitAll()   // preflight CORS sin token
                        .pathMatchers("/actuator/health/**").permitAll()
                        .pathMatchers("/api/**").hasAuthority("SCOPE_" + props.scope())
                        .anyExchange().denyAll())
                .oauth2ResourceServer(o -> o.jwt(Customizer.withDefaults()))
                .build();
    }

    /** CORS sin permisos de mas: solo los origenes del frontend, los metodos y cabeceras que se usan. */
    @Bean
    CorsConfigurationSource cors(GatewayProperties props) {
        CorsConfiguration c = new CorsConfiguration();
        c.setAllowedOrigins(props.origenes());
        c.setAllowedMethods(List.of("GET", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"));
        c.setAllowedHeaders(List.of("Authorization", "Content-Type", "Accept"));
        c.setMaxAge(Duration.ofHours(1));
        UrlBasedCorsConfigurationSource source = new UrlBasedCorsConfigurationSource();
        source.registerCorsConfiguration("/api/**", c);
        return source;
    }
}
