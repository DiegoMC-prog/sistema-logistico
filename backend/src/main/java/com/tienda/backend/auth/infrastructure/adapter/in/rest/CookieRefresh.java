package com.tienda.backend.auth.infrastructure.adapter.in.rest;

import com.tienda.backend.auth.infrastructure.config.JwtProperties;
import com.tienda.backend.shared.domain.exception.AccesoDenegadoException;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpHeaders;
import org.springframework.http.ResponseCookie;
import org.springframework.stereotype.Component;

import java.time.Duration;
import java.util.Set;

/**
 * El refresh token viaja en una cookie que el JavaScript del navegador no puede leer, así que un XSS no puede
 * llevárselo (en localStorage sí podía):
 * <ul>
 *   <li>{@code HttpOnly}: invisible para {@code document.cookie}.</li>
 *   <li>{@code SameSite=Strict}: otro sitio no puede hacer que el navegador la envíe (CSRF). El frontend llama a la
 *       API desde el mismo origen (Nginx en Docker, proxy de {@code ng serve} en desarrollo).</li>
 *   <li>{@code Path=/api/v1/auth}: solo viaja a refresh y logout, no al resto de la API.</li>
 *   <li>{@code Secure}: solo por HTTPS. Los navegadores la aceptan también en http://localhost; se puede apagar con
 *       COOKIE_SECURE=false para probar desde otra máquina por HTTP.</li>
 * </ul>
 */
@Component
public class CookieRefresh {
    public static final String NOMBRE = "refresh_token";
    private static final String RUTA = "/api/v1/auth";
    /** Valores de Sec-Fetch-Site aceptados: la propia app o una navegación directa del usuario. */
    private static final Set<String> ORIGENES_PROPIOS = Set.of("same-origin", "none");

    private final Duration vida;
    private final boolean secure;

    public CookieRefresh(JwtProperties propiedades,
                         @Value("${app.seguridad.cookie.secure:true}") boolean secure) {
        this.vida = Duration.ofDays(propiedades.refreshDias());
        this.secure = secure;
    }

    public void escribir(HttpServletResponse response, String refreshToken) {
        response.addHeader(HttpHeaders.SET_COOKIE, base(refreshToken).maxAge(vida).build().toString());
    }

    /**
     * Segunda barrera contra CSRF además de SameSite=Strict: los navegadores actuales marcan con Sec-Fetch-Site las
     * peticiones lanzadas desde otro sitio. Un cliente que no es navegador (curl, Postman) no la envía y no lleva
     * la cookie de nadie, así que se deja pasar.
     */
    public void exigirMismoOrigen(HttpServletRequest request) {
        String sitio = request.getHeader("Sec-Fetch-Site");
        if (sitio != null && !ORIGENES_PROPIOS.contains(sitio)) {
            throw new AccesoDenegadoException("Petición rechazada: no proviene de la propia aplicación.");
        }
    }

    public void borrar(HttpServletResponse response) {
        response.addHeader(HttpHeaders.SET_COOKIE, base("").maxAge(Duration.ZERO).build().toString());
    }

    private ResponseCookie.ResponseCookieBuilder base(String valor) {
        return ResponseCookie.from(NOMBRE, valor)
                .httpOnly(true)
                .secure(secure)
                .sameSite("Strict")
                .path(RUTA);
    }
}
