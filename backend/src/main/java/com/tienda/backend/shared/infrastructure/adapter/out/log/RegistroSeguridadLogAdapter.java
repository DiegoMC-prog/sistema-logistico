package com.tienda.backend.shared.infrastructure.adapter.out.log;

import com.tienda.backend.shared.application.model.TipoEventoSeguridad;
import com.tienda.backend.shared.application.port.out.RegistroSeguridadPort;
import com.tienda.backend.shared.infrastructure.config.security.UsuarioActual;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;
import org.springframework.web.context.request.RequestContextHolder;
import org.springframework.web.context.request.ServletRequestAttributes;

/**
 * Escribe cada evento de seguridad como una línea del logger {@code SEGURIDAD}, en formato clave=valor para poder
 * filtrarla con grep:
 * <pre>evento=LOGIN_FALLIDO actor=- sujeto=juan ip=203.0.113.7 detalle=""</pre>
 * Su nivel se controla con {@code logging.level.SEGURIDAD} (variable LOG_SEGURIDAD).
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
        String actor = UsuarioActual.id().isPresent() ? limpiar(UsuarioActual.nombre(), SUJETO_MAX) : null;
        String detalleLimpio = limpiar(detalle, DETALLE_MAX);
        LOG.info("evento={} actor={} sujeto={} ip={} detalle=\"{}\"", tipo, valor(actor),
                valor(limpiar(sujeto, SUJETO_MAX)), valor(ipActual()),
                detalleLimpio == null ? "" : detalleLimpio.replace('"', '\''));
    }

    /** IP del cliente de la petición en curso (con SERVER_FORWARD_HEADERS_STRATEGY=native, la real detrás de Nginx). */
    private static String ipActual() {
        if (RequestContextHolder.getRequestAttributes() instanceof ServletRequestAttributes atributos) {
            return limpiar(atributos.getRequest().getRemoteAddr(), IP_MAX);
        }
        return null;
    }

    /** Quita saltos de línea y caracteres de control (impide falsificar líneas del log) y recorta al máximo. */
    static String limpiar(String texto, int maximo) {
        if (texto == null) {
            return null;
        }
        String limpio = texto.replaceAll("\\p{Cntrl}", " ").trim();
        return limpio.length() > maximo ? limpio.substring(0, maximo) : limpio;
    }

    private static String valor(String texto) {
        return texto == null || texto.isEmpty() ? "-" : texto;
    }
}
