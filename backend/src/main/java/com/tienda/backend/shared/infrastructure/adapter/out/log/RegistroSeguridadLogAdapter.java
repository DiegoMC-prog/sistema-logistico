package com.tienda.backend.shared.infrastructure.adapter.out.log;

import com.tienda.backend.shared.application.model.TipoEventoSeguridad;
import com.tienda.backend.shared.application.port.out.RegistroSeguridadPort;
import com.tienda.backend.shared.infrastructure.config.security.UsuarioActual;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;

import java.nio.charset.StandardCharsets;

/**
 * Escribe cada evento de seguridad como una línea del logger {@code SEGURIDAD}, en formato clave=valor para poder
 * filtrarla con grep:
 * <pre>evento=LOGIN_FALLIDO actor=- sujeto=juan ip=203.0.113.7 detalle="..."</pre>
 * Su nivel se controla con {@code logging.level.SEGURIDAD} (variable LOG_SEGURIDAD).
 *
 * <p>Los valores vienen en parte del cliente (el usuario con que intenta entrar, la ruta pedida). Para que nadie pueda
 * falsificar un evento, en actor/sujeto/ip se codifica en %XX todo lo que no sea un carácter seguro, y en el detalle
 * los caracteres de control, las comillas y el "=": un login con usuario {@code "x evento=LOGIN_OK"} queda como
 * {@code sujeto=x%20evento%3DLOGIN_OK} y no como un segundo evento en la misma línea.
 */
@Component
public class RegistroSeguridadLogAdapter implements RegistroSeguridadPort {

    private static final Logger LOG = LoggerFactory.getLogger("SEGURIDAD");
    private static final int SUJETO_MAX = 150;
    private static final int DETALLE_MAX = 500;
    private static final int IP_MAX = 45;

    @Override
    public void registrar(TipoEventoSeguridad tipo, String sujeto, String detalle) {
        if (!LOG.isInfoEnabled()) {
            return;
        }
        // Sin usuario identificado (login, olvidé mi contraseña) el actor queda vacío
        String actor = UsuarioActual.id().isPresent() ? UsuarioActual.nombre() : null;
        LOG.info("evento={} actor={} sujeto={} ip={} detalle=\"{}\"", tipo, campo(actor, SUJETO_MAX),
                campo(sujeto, SUJETO_MAX), campo(ipActual(), IP_MAX), detalle(detalle));
    }

    /** IP del cliente de la petición en curso (con SERVER_FORWARD_HEADERS_STRATEGY=native, la real detrás de Nginx). */
    private static String ipActual() {
        if (RequestContextHolder.getRequestAttributes() instanceof ServletRequestAttributes atributos) {
            return atributos.getRequest().getRemoteAddr();
        }
        return null;
    }

    /** Valor sin comillas: solo letras, dígitos y {@code . _ @ : + -}; todo lo demás va como %XX. "-" si está vacío. */
    static String campo(String texto, int maximo) {
        if (texto == null || texto.isBlank()) {
            return "-";
        }
        String recortado = texto.length() > maximo ? texto.substring(0, maximo) : texto;
        StringBuilder sb = new StringBuilder();
        for (byte b : recortado.getBytes(StandardCharsets.UTF_8)) {
            char c = (char) (b & 0xFF);
            if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || "._@:+-".indexOf(c) >= 0) {
                sb.append(c);
            } else {
                sb.append('%').append(String.format("%02X", b & 0xFF));
            }
        }
        return sb.toString();
    }

    /** Texto legible entre comillas: se codifican los caracteres de control, las comillas, el "=" y el "%". */
    static String detalle(String texto) {
        if (texto == null) {
            return "";
        }
        String recortado = texto.length() > DETALLE_MAX ? texto.substring(0, DETALLE_MAX) : texto;
        StringBuilder sb = new StringBuilder();
        recortado.codePoints().forEach(cp -> {
            if (Character.isISOControl(cp) || cp == '"' || cp == '=' || cp == '%') {
                sb.append('%').append(String.format("%02X", cp));
            } else {
                sb.appendCodePoint(cp);
            }
        });
        return sb.toString();
    }
}
