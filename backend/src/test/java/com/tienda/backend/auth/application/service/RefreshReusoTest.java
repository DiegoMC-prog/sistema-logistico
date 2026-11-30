package com.tienda.backend.auth.application.service;

import com.tienda.backend.auth.application.port.in.VerificarCredencialesUseCase;
import com.tienda.backend.auth.application.port.out.LimitadorSolicitudesPort;
import com.tienda.backend.auth.application.port.out.NotificadorCambioPasswordPort;
import com.tienda.backend.auth.application.port.out.PasswordVerifierPort;
import com.tienda.backend.auth.application.port.out.RevocacionTokensPort;
import com.tienda.backend.auth.application.port.out.SesionRepositoryPort;
import com.tienda.backend.auth.application.port.out.TokenPort;
import com.tienda.backend.auth.application.port.out.UsuarioAutenticacionPort;
import com.tienda.backend.auth.domain.exception.RefreshTokenInvalidoException;
import com.tienda.backend.auth.domain.model.Sesion;
import com.tienda.backend.shared.application.model.TipoEventoSeguridad;
import com.tienda.backend.shared.application.port.out.RegistroSeguridadPort;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.time.LocalDateTime;
import java.util.Optional;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class RefreshReusoTest {
    private static final Long USUARIO = 7L;

    private SesionRepositoryPort sesiones;
    private RevocacionTokensPort revocacion;
    private RegistroSeguridadPort registro;
    private AuthService servicio;

    @BeforeEach
    void preparar() {
        sesiones = mock(SesionRepositoryPort.class);
        revocacion = mock(RevocacionTokensPort.class);
        registro = mock(RegistroSeguridadPort.class);
        TokenPort tokens = mock(TokenPort.class);
        when(tokens.hashRefreshToken(anyString())).thenAnswer(i -> "hash-" + i.getArgument(0));
        servicio = new AuthService(mock(UsuarioAutenticacionPort.class), sesiones, tokens, revocacion,
                mock(PasswordVerifierPort.class), mock(NotificadorCambioPasswordPort.class),
                mock(VerificarCredencialesUseCase.class), mock(LimitadorSolicitudesPort.class), registro, 20, 15);
        when(sesiones.findByRefreshTokenHash(anyString())).thenReturn(Optional.empty());
    }

    private Sesion rotadaHace(long segundos) {
        LocalDateTime ahora = LocalDateTime.now();
        return new Sesion(1L, USUARIO, "hash-NUEVO", ahora.plusDays(7), null, "ip", "ua",
                "hash-VIEJO", ahora.minusSeconds(segundos));
    }

    @Test
    void unTokenYaRotadoQueReapareceDespuesDeLaGraciaCierraTodasLasSesiones() {
        when(sesiones.findByRefreshTokenHashAnterior("hash-VIEJO")).thenReturn(Optional.of(rotadaHace(120)));

        assertThatThrownBy(() -> servicio.refrescar("VIEJO")).isInstanceOf(RefreshTokenInvalidoException.class);

        verify(sesiones).revocarTodasDeUsuario(eq(USUARIO), any());
        verify(revocacion).revocar(USUARIO);
        verify(registro).registrar(eq(TipoEventoSeguridad.REFRESH_REUTILIZADO), anyString(), anyString());
    }

    @Test
    void dentroDeLaGraciaEsLaCarreraDeDosPestanasYNoCierraNada() {
        when(sesiones.findByRefreshTokenHashAnterior("hash-VIEJO")).thenReturn(Optional.of(rotadaHace(2)));

        assertThatThrownBy(() -> servicio.refrescar("VIEJO")).isInstanceOf(RefreshTokenInvalidoException.class);

        verify(sesiones, never()).revocarTodasDeUsuario(anyLong(), any());
        verify(revocacion, never()).revocar(anyLong());
    }

    @Test
    void alRotarSeGuardaElHashAnterior() {
        Sesion sesion = new Sesion(1L, USUARIO, "hash-A", LocalDateTime.now().plusDays(1), null, "ip", "ua", null, null);
        LocalDateTime ahora = LocalDateTime.now();

        sesion.rotar("hash-B", ahora.plusDays(7), ahora);

        assertThat(sesion.getRefreshTokenHash()).isEqualTo("hash-B");
        assertThat(sesion.getRefreshTokenHashAnterior()).isEqualTo("hash-A");
        assertThat(sesion.getRotadaAt()).isEqualTo(ahora);
    }
}
