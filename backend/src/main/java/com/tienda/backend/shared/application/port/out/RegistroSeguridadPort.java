package com.tienda.backend.shared.application.port.out;

import com.tienda.backend.shared.application.model.TipoEventoSeguridad;

/**
 * Registro de eventos de seguridad para el log de los desarrolladores (OWASP A09). Quién lo hizo (usuario autenticado) y desde qué IP los completa el adaptador a
 * partir de la petición en curso. Nunca debe recibir contraseñas ni tokens.
 *
 * <p>Registrar no puede romper la operación de negocio: si el registro falla, solo se avisa en el log.
 */
public interface RegistroSeguridadPort {

    /**
     * @param sujeto  sobre quién o qué recae el evento (username, identificador de login, nombre de rol...); puede ser null
     * @param detalle texto libre breve; puede ser null
     */
    void registrar(TipoEventoSeguridad tipo, String sujeto, String detalle);
}
