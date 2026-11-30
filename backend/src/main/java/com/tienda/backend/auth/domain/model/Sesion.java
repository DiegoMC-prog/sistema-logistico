package com.tienda.backend.auth.domain.model;

import lombok.EqualsAndHashCode;
import lombok.Getter;

import java.time.Duration;
import java.time.LocalDateTime;

/** Un inicio de sesión (un dispositivo). Su refresh token se guarda solo como hash y se rota en cada renovación. */
@Getter
@EqualsAndHashCode(onlyExplicitlyIncluded = true)
public class Sesion {
    @EqualsAndHashCode.Include
    private final Long id;

    private final Long usuarioId;
    private final String ip;
    private final String userAgent;

    private String refreshTokenHash;
    private LocalDateTime expiraAt;
    private LocalDateTime revocadaAt;
    /** Hash del refresh token que reemplazó la última rotación, y cuándo: sirve para detectar su reuso. */
    private String refreshTokenHashAnterior;
    private LocalDateTime rotadaAt;

    public Sesion(Long id, Long usuarioId, String refreshTokenHash, LocalDateTime expiraAt,
                  LocalDateTime revocadaAt, String ip, String userAgent,
                  String refreshTokenHashAnterior, LocalDateTime rotadaAt) {
        this.id = id;
        this.usuarioId = usuarioId;
        this.refreshTokenHash = refreshTokenHash;
        this.expiraAt = expiraAt;
        this.revocadaAt = revocadaAt;
        this.ip = ip;
        this.userAgent = userAgent;
        this.refreshTokenHashAnterior = refreshTokenHashAnterior;
        this.rotadaAt = rotadaAt;
    }

    public static Sesion nueva(Long usuarioId, String refreshTokenHash, LocalDateTime expiraAt,
                               String ip, String userAgent) {
        return new Sesion(null, usuarioId, refreshTokenHash, expiraAt, null, ip, userAgent, null, null);
    }

    public boolean estaVigente(LocalDateTime ahora) {
        return revocadaAt == null && expiraAt.isAfter(ahora);
    }

    public void revocar(LocalDateTime ahora) {
        if (revocadaAt == null) {
            this.revocadaAt = ahora;
        }
    }

    /** Rotación: el refresh token anterior deja de servir, pero se recuerda para detectar si alguien lo reusa. */
    public void rotar(String nuevoHash, LocalDateTime nuevaExpiracion, LocalDateTime ahora) {
        this.refreshTokenHashAnterior = this.refreshTokenHash;
        this.rotadaAt = ahora;
        this.refreshTokenHash = nuevoHash;
        this.expiraAt = nuevaExpiracion;
    }

    /**
     * Se presentó el refresh token anterior (ya rotado). Dentro del margen de gracia es la carrera normal de dos
     * pestañas renovando a la vez; pasado ese margen solo puede ser una copia del token: robo.
     */
    public boolean reusoSospechoso(LocalDateTime ahora, Duration gracia) {
        return rotadaAt != null && rotadaAt.plus(gracia).isBefore(ahora);
    }
}
