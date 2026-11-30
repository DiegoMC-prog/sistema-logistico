package com.tienda.backend.auth.application.port.out;

import java.time.Duration;

public interface LimitadorSolicitudesPort {
    /** Registra una solicitud de {@code clave} (p. ej. una IP) y dice si todavía está dentro del límite. */
    boolean permitir(String clave);

    /** Igual que {@link #permitir(String)}, con un límite propio: como mucho {@code maximo} solicitudes por {@code ventana}. */
    boolean permitir(String clave, int maximo, Duration ventana);

    /** Solo consulta, sin registrar nada: true si {@code clave} ya alcanzó {@code maximo} solicitudes en la {@code ventana}. */
    boolean superado(String clave, int maximo, Duration ventana);
}
