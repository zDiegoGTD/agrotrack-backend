package cl.agrotrack.gateway;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.context.properties.ConfigurationPropertiesScan;

/**
 * API Manager de AgroTrack para el despliegue local (reemplaza a AWS API
 * Gateway con el mismo contrato): una ruta por endpoint, authorizer JWT que
 * valida firma, issuer, audience, vigencia y scope, CORS acotado y la cabecera
 * que identifica al Gateway ante el BFF.
 */
@SpringBootApplication
@ConfigurationPropertiesScan
public class GatewayApplication {
    public static void main(String[] args) {
        SpringApplication.run(GatewayApplication.class, args);
    }
}
