package cl.agrotrack.gateway;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.cloud.gateway.filter.factory.DedupeResponseHeaderGatewayFilterFactory.Strategy;
import org.springframework.cloud.gateway.route.RouteLocator;
import org.springframework.cloud.gateway.route.builder.RouteLocatorBuilder;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.HttpMethod;

/**
 * Una ruta por endpoint (como en AWS API Gateway). Lo que no esta declarado
 * responde 404 sin llegar al BFF.
 */
@Configuration
public class RutasConfig {

    private static final Logger log = LoggerFactory.getLogger(RutasConfig.class);

    @Bean
    RouteLocator rutas(RouteLocatorBuilder builder, GatewayProperties props) {
        RouteLocatorBuilder.Builder rutas = builder.routes();
        for (String definicion : props.rutas()) {
            String[] partes = definicion.trim().split("\\s+");
            HttpMethod metodo = HttpMethod.valueOf(partes[0]);
            String path = partes[1];
            rutas.route(definicion, r -> r.method(metodo).and().path(path)
                    .filters(f -> {
                        if (props.secreto() != null && !props.secreto().isBlank()) {
                            f.setRequestHeader("X-Origen-Gateway", props.secreto());
                        }
                        // CORS es trabajo del gateway (como en AWS API Gateway): hacia el BFF la
                        // llamada es servidor a servidor, asi que no viaja el Origin del navegador.
                        f.removeRequestHeader("Origin");
                        // Por si el BFF igual responde CORS: el navegador no debe ver la cabecera dos veces.
                        return f.dedupeResponseHeader(
                                "Access-Control-Allow-Origin Access-Control-Allow-Credentials Vary",
                                Strategy.RETAIN_FIRST.name());
                    })
                    .uri(props.bffUrl()));
        }
        log.info("[gateway] {} rutas hacia {}", props.rutas().size(), props.bffUrl());
        return rutas.build();
    }
}
