package cl.agrotrack.gateway;

import java.util.List;
import org.springframework.boot.context.properties.ConfigurationProperties;

/**
 * Todo lo configurable del Gateway, centralizado en application.yml.
 *
 * @param bffUrl     destino de todas las rutas (el BFF vuelve a validar el JWT)
 * @param secreto    valor de X-Origen-Gateway; el BFF niega lo que no lo traiga
 * @param scope      scope obligatorio en el token (claim scp)
 * @param origenes   origenes CORS permitidos
 * @param rutas      una entrada "METODO /ruta" por endpoint del backend
 */
@ConfigurationProperties("agrotrack.gateway")
public record GatewayProperties(String bffUrl, String secreto, String scope,
                                List<String> origenes, List<String> rutas) {
}
