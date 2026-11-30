package com.tienda.backend.auth.application.service;

import com.tienda.backend.auth.application.model.LoginComando;
import com.tienda.backend.auth.application.port.in.VerificarCredencialesUseCase;
import com.tienda.backend.auth.application.port.out.BloqueoCuentaPort;
import com.tienda.backend.auth.application.port.out.NotificadorCambioPasswordPort;
import com.tienda.backend.auth.application.port.out.PasswordVerifierPort;
import com.tienda.backend.auth.application.port.out.RevocacionTokensPort;
import com.tienda.backend.auth.application.port.out.SesionRepositoryPort;
import com.tienda.backend.auth.application.port.out.TokenPort;
import com.tienda.backend.auth.application.port.out.UsuarioAutenticacionPort;
import com.tienda.backend.auth.domain.exception.CredencialesInvalidasException;
import com.tienda.backend.auth.domain.exception.CuentaBloqueadaException;
import com.tienda.backend.auth.infrastructure.adapter.out.limite.LimitadorSolicitudesMemoriaAdapter;
import com.tienda.backend.shared.domain.exception.DemasiadasSolicitudesException;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.Optional;

import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

class LoginLimitesTest {
    private UsuarioAutenticacionPort usuarios;
    private LimitadorSolicitudesMemoriaAdapter limitador;
    private VerificadorCredenciales verificador;

    @BeforeEach
    void preparar() {
        usuarios = mock(UsuarioAutenticacionPort.class);
        PasswordVerifierPort passwords = mock(PasswordVerifierPort.class);
        when(passwords.encode(anyString())).thenReturn("hash-ficticio");
        when(usuarios.buscarCredencialesPorIdentificador(anyString())).thenReturn(Optional.empty());
        limitador = new LimitadorSolicitudesMemoriaAdapter();
        verificador = new VerificadorCredenciales(usuarios, passwords, mock(BloqueoCuentaPort.class), limitador, 5, 15);
    }

    @Test
    void unaCuentaInexistenteSeBloqueaIgualQueUnaReal() {
        for (int i = 1; i < 5; i++) {
            assertThatThrownBy(() -> verificador.verificar("fantasma", "x"))
                    .isInstanceOf(CredencialesInvalidasException.class);
        }
        // El quinto fallo bloquea, como en una cuenta real (BloqueoCuentaPort.registrarFallo)
        assertThatThrownBy(() -> verificador.verificar("fantasma", "x")).isInstanceOf(CuentaBloqueadaException.class);
        assertThatThrownBy(() -> verificador.verificar("fantasma", "x")).isInstanceOf(CuentaBloqueadaException.class);
    }

    @Test
    void limitaLosIntentosFallidosPorIpAunqueSeanCuentasDistintas() {
        AuthService auth = new AuthService(usuarios, mock(SesionRepositoryPort.class), mock(TokenPort.class),
                mock(RevocacionTokensPort.class), mock(PasswordVerifierPort.class),
                mock(NotificadorCambioPasswordPort.class), verificador, limitador,
                mock(com.tienda.backend.shared.application.port.out.RegistroSeguridadPort.class), 3, 15);

        for (int i = 0; i < 3; i++) {
            String usuario = "usuario" + i;
            assertThatThrownBy(() -> auth.login(new LoginComando(usuario, "Verano2026", "203.0.113.7", "ua")))
                    .isInstanceOf(CredencialesInvalidasException.class);
        }
        assertThatThrownBy(() -> auth.login(new LoginComando("otro", "Verano2026", "203.0.113.7", "ua")))
                .isInstanceOf(DemasiadasSolicitudesException.class)
                .isNotInstanceOf(CuentaBloqueadaException.class);
        // Otra IP no se ve afectada
        assertThatThrownBy(() -> auth.login(new LoginComando("otro", "Verano2026", "198.51.100.1", "ua")))
                .isInstanceOf(CredencialesInvalidasException.class);
    }
}
