package com.tienda.backend.auth.application.service;

import com.tienda.backend.auth.application.model.ContactoUsuario;
import com.tienda.backend.auth.application.model.CredencialesUsuario;
import com.tienda.backend.auth.application.model.DatosAcceso;
import com.tienda.backend.auth.application.model.LoginComando;
import com.tienda.backend.auth.application.model.OrigenCambioPassword;
import com.tienda.backend.auth.application.model.ParTokens;
import com.tienda.backend.auth.application.port.in.CambiarPasswordUseCase;
import com.tienda.backend.auth.application.port.in.CerrarSesionUseCase;
import com.tienda.backend.auth.application.port.in.LoginUseCase;
import com.tienda.backend.auth.application.port.in.ObtenerPerfilUseCase;
import com.tienda.backend.auth.application.port.in.RefrescarSesionUseCase;
import com.tienda.backend.auth.application.port.in.RevocarAccesoUseCase;
import com.tienda.backend.auth.application.port.in.VerificarCredencialesUseCase;
import com.tienda.backend.auth.application.port.out.LimitadorSolicitudesPort;
import com.tienda.backend.auth.application.port.out.NotificadorCambioPasswordPort;
import com.tienda.backend.auth.application.port.out.PasswordVerifierPort;
import com.tienda.backend.auth.application.port.out.RevocacionTokensPort;
import com.tienda.backend.auth.application.port.out.SesionRepositoryPort;
import com.tienda.backend.auth.application.port.out.TokenPort;
import com.tienda.backend.auth.application.port.out.UsuarioAutenticacionPort;
import com.tienda.backend.auth.domain.exception.CambioPasswordInvalidoException;
import com.tienda.backend.auth.domain.exception.CredencialesInvalidasException;
import com.tienda.backend.auth.domain.exception.RefreshTokenInvalidoException;
import com.tienda.backend.auth.domain.model.PoliticaPassword;
import com.tienda.backend.auth.domain.exception.CuentaBloqueadaException;
import com.tienda.backend.auth.domain.model.Sesion;
import com.tienda.backend.shared.application.model.TipoEventoSeguridad;
import com.tienda.backend.shared.application.port.out.RegistroSeguridadPort;
import com.tienda.backend.shared.domain.exception.AutenticacionException;
import com.tienda.backend.shared.domain.exception.DemasiadasSolicitudesException;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;

import java.time.Duration;
import java.time.LocalDateTime;
import java.util.List;
import java.util.Optional;

@Service
public class AuthService implements LoginUseCase, RefrescarSesionUseCase, CerrarSesionUseCase,
        CambiarPasswordUseCase, ObtenerPerfilUseCase, RevocarAccesoUseCase {

    /** Margen tras una rotación en que el token anterior aún puede llegar sin ser robo (dos pestañas a la vez). */
    static final Duration GRACIA_ROTACION = Duration.ofSeconds(30);

    private final UsuarioAutenticacionPort usuarioAutenticacionPort;
    private final SesionRepositoryPort sesionRepositoryPort;
    private final TokenPort tokenPort;
    private final RevocacionTokensPort revocacionTokensPort;
    private final PasswordVerifierPort passwordVerifierPort;
    private final NotificadorCambioPasswordPort notificadorCambioPasswordPort;
    private final VerificarCredencialesUseCase verificarCredenciales;
    private final LimitadorSolicitudesPort limitadorSolicitudesPort;
    private final int fallosPorIp;
    private final Duration ventanaFallosPorIp;
    private final RegistroSeguridadPort registroSeguridad;

    public AuthService(UsuarioAutenticacionPort usuarioAutenticacionPort,
                       SesionRepositoryPort sesionRepositoryPort,
                       TokenPort tokenPort,
                       RevocacionTokensPort revocacionTokensPort,
                       PasswordVerifierPort passwordVerifierPort,
                       NotificadorCambioPasswordPort notificadorCambioPasswordPort,
                       VerificarCredencialesUseCase verificarCredenciales,
                       LimitadorSolicitudesPort limitadorSolicitudesPort,
                       RegistroSeguridadPort registroSeguridad,
                       @Value("${app.auth.login.fallos-por-ip:20}") int fallosPorIp,
                       @Value("${app.auth.login.ventana-minutos:15}") int ventanaMinutos) {
        this.usuarioAutenticacionPort = usuarioAutenticacionPort;
        this.sesionRepositoryPort = sesionRepositoryPort;
        this.tokenPort = tokenPort;
        this.revocacionTokensPort = revocacionTokensPort;
        this.passwordVerifierPort = passwordVerifierPort;
        this.notificadorCambioPasswordPort = notificadorCambioPasswordPort;
        this.verificarCredenciales = verificarCredenciales;
        this.limitadorSolicitudesPort = limitadorSolicitudesPort;
        this.registroSeguridad = registroSeguridad;
        this.fallosPorIp = fallosPorIp;
        this.ventanaFallosPorIp = Duration.ofMinutes(Math.max(ventanaMinutos, 1));
    }

    /**
     * Acepta usuario o correo (RF-01) y bloquea la cuenta tras varios intentos fallidos (R06). Además limita los
     * intentos fallidos por IP: el bloqueo por cuenta no frena a quien prueba una contraseña común contra muchas cuentas.
     */
    @Override
    @Transactional
    public ParTokens login(LoginComando comando) {
        String claveIp = "login-ip:" + (comando.ip() == null ? "desconocida" : comando.ip());
        if (fallosPorIp > 0 && limitadorSolicitudesPort.superado(claveIp, fallosPorIp, ventanaFallosPorIp)) {
            registroSeguridad.registrar(TipoEventoSeguridad.LIMITE_IP_LOGIN, comando.username(), null);
            throw new DemasiadasSolicitudesException(
                    "Demasiados intentos fallidos desde esta conexión. Intente de nuevo en unos minutos.");
        }
        Long usuarioId;
        try {
            usuarioId = verificarCredenciales.verificar(comando.username(), comando.password());
        } catch (AutenticacionException | DemasiadasSolicitudesException e) {
            registroSeguridad.registrar(e instanceof CuentaBloqueadaException
                    ? TipoEventoSeguridad.CUENTA_BLOQUEADA : TipoEventoSeguridad.LOGIN_FALLIDO, comando.username(), null);
            if (fallosPorIp > 0) {
                limitadorSolicitudesPort.permitir(claveIp, fallosPorIp, ventanaFallosPorIp);
            }
            throw e;
        }

        DatosAcceso datos = usuarioAutenticacionPort.cargarDatosAcceso(usuarioId)
                .orElseThrow(CredencialesInvalidasException::new);

        String refreshToken = tokenPort.generarRefreshToken();
        Sesion sesion = Sesion.nueva(
                datos.usuarioId(),
                tokenPort.hashRefreshToken(refreshToken),
                LocalDateTime.now().plusDays(tokenPort.diasDeVidaRefresh()),
                comando.ip(),
                comando.userAgent());
        sesionRepositoryPort.save(sesion);
        registroSeguridad.registrar(TipoEventoSeguridad.LOGIN_OK, datos.username(), null);

        return new ParTokens(tokenPort.emitirAcceso(datos), refreshToken,
                tokenPort.segundosDeVidaAcceso(), datos.passwordTemporal());
    }

    /** Si el usuario ya no está activo la sesión se revoca y se persiste, por eso no se revierte la transacción. */
    @Override
    @Transactional(noRollbackFor = RefreshTokenInvalidoException.class)
    public ParTokens refrescar(String refreshToken) {
        LocalDateTime ahora = LocalDateTime.now();
        String hash = tokenPort.hashRefreshToken(refreshToken == null ? "" : refreshToken);
        Optional<Sesion> encontrada = sesionRepositoryPort.findByRefreshTokenHash(hash);
        if (encontrada.isEmpty()) {
            detectarReuso(hash, ahora);
            throw new RefreshTokenInvalidoException();
        }
        Sesion sesion = encontrada.get();

        if (!sesion.estaVigente(ahora)) {
            throw new RefreshTokenInvalidoException();
        }

        Optional<DatosAcceso> datos = usuarioAutenticacionPort.cargarDatosAcceso(sesion.getUsuarioId())
                .filter(DatosAcceso::activo);
        if (datos.isEmpty()) {
            sesion.revocar(ahora);
            sesionRepositoryPort.save(sesion);
            throw new RefreshTokenInvalidoException();
        }

        String nuevoRefresh = tokenPort.generarRefreshToken();
        sesion.rotar(tokenPort.hashRefreshToken(nuevoRefresh), ahora.plusDays(tokenPort.diasDeVidaRefresh()), ahora);
        sesionRepositoryPort.save(sesion);

        return new ParTokens(tokenPort.emitirAcceso(datos.get()), nuevoRefresh,
                tokenPort.segundosDeVidaAcceso(), datos.get().passwordTemporal());
    }

    @Override
    @Transactional
    public void cerrarSesion(String refreshToken) {
        if (refreshToken == null || refreshToken.isBlank()) {
            return;
        }
        sesionRepositoryPort.findByRefreshTokenHash(tokenPort.hashRefreshToken(refreshToken))
                .ifPresent(sesion -> {
                    sesion.revocar(LocalDateTime.now());
                    sesionRepositoryPort.save(sesion);
                });
    }

    @Override
    @Transactional
    public void cerrarTodas(Long usuarioId) {
        revocarAcceso(usuarioId);
        registroSeguridad.registrar(TipoEventoSeguridad.CIERRE_TODAS_SESIONES, null, null);
    }

    @Override
    @Transactional
    public void cambiarPassword(Long usuarioId, String passwordActual, String passwordNueva) {
        CredencialesUsuario credenciales = usuarioAutenticacionPort.buscarCredencialesPorId(usuarioId)
                .orElseThrow(CredencialesInvalidasException::new);

        if (passwordActual == null || !passwordVerifierPort.matches(passwordActual, credenciales.passwordHash())) {
            throw new CambioPasswordInvalidoException("La contraseña actual es incorrecta");
        }
        PoliticaPassword.validar(passwordNueva);
        if (passwordVerifierPort.matches(passwordNueva, credenciales.passwordHash())) {
            throw new CambioPasswordInvalidoException("La nueva contraseña debe ser distinta de la actual");
        }

        usuarioAutenticacionPort.guardarPassword(usuarioId, passwordVerifierPort.encode(passwordNueva));
        revocarAcceso(usuarioId);
        registroSeguridad.registrar(TipoEventoSeguridad.PASSWORD_CAMBIADA, null, null);
        usuarioAutenticacionPort.buscarContactoPorId(usuarioId)
                .ifPresent(c -> notificadorCambioPasswordPort.avisarCambio(c, OrigenCambioPassword.CAMBIO_PROPIO));
    }

    @Override
    @Transactional(readOnly = true)
    public DatosAcceso obtenerPerfil(Long usuarioId) {
        return usuarioAutenticacionPort.cargarDatosAcceso(usuarioId)
                .orElseThrow(CredencialesInvalidasException::new);
    }

    /** Se ejecuta tras confirmarse el cambio que originó el evento, así que necesita su propia transacción. */
    @Override
    @Transactional(propagation = Propagation.REQUIRES_NEW)
    public void revocarAccesoDeUsuario(Long usuarioId) {
        revocarAcceso(usuarioId);
    }

    @Override
    @Transactional(propagation = Propagation.REQUIRES_NEW)
    public void revocarAccesoDeRol(Long rolId) {
        List<Long> usuarioIds = usuarioAutenticacionPort.usuarioIdsPorRol(rolId);
        usuarioIds.forEach(this::revocarAcceso);
    }

    /**
     * Un refresh token ya rotado que vuelve a aparecer fuera del margen de gracia es una copia: alguien se lo llevó.
     * Como no se sabe quién es el legítimo, se cierran todas las sesiones del usuario (también la del atacante).
     */
    private void detectarReuso(String hash, LocalDateTime ahora) {
        sesionRepositoryPort.findByRefreshTokenHashAnterior(hash)
                .filter(s -> s.reusoSospechoso(ahora, GRACIA_ROTACION))
                .ifPresent(s -> {
                    revocarAcceso(s.getUsuarioId());
                    registroSeguridad.registrar(TipoEventoSeguridad.REFRESH_REUTILIZADO,
                            usuarioAutenticacionPort.buscarContactoPorId(s.getUsuarioId())
                                    .map(ContactoUsuario::username).orElse("id:" + s.getUsuarioId()),
                            "refresh token ya rotado presentado de nuevo: se cerraron todas sus sesiones");
                });
    }

    private void revocarAcceso(Long usuarioId) {
        sesionRepositoryPort.revocarTodasDeUsuario(usuarioId, LocalDateTime.now());
        revocacionTokensPort.revocar(usuarioId);
    }
}
