package com.tienda.backend.usuario.application.service;

import com.tienda.backend.rol.domain.model.Rol;
import com.tienda.backend.shared.application.port.out.EnviadorCorreoPort;
import com.tienda.backend.shared.application.port.out.UsuarioActualPort;
import com.tienda.backend.shared.domain.exception.AccesoDenegadoException;
import com.tienda.backend.usuario.application.model.EditarUsuarioComando;
import com.tienda.backend.usuario.application.port.out.PasswordGeneratorPort;
import com.tienda.backend.usuario.application.port.out.PasswordHasherPort;
import com.tienda.backend.usuario.application.port.out.RolConsultaPort;
import com.tienda.backend.usuario.application.port.out.UsuarioRepositoryPort;
import com.tienda.backend.usuario.domain.model.Usuario;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.context.ApplicationEventPublisher;

import java.util.List;
import java.util.Optional;
import java.util.Set;

import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/** Quien administra usuarios no puede actuar sobre alguien con más permisos ni repartir permisos que no tiene. */
class UsuarioServiceEscaladaTest {
    private static final Long ADMIN_ID = 1L;
    private static final Long SUPERVISOR_ID = 2L;
    private static final Long ROL_ADMIN = 10L;
    private static final Long ROL_SUPERVISOR = 20L;

    private UsuarioRepositoryPort usuarios;
    private RolConsultaPort roles;
    private UsuarioActualPort actual;
    private UsuarioService servicio;

    @BeforeEach
    void preparar() {
        usuarios = mock(UsuarioRepositoryPort.class);
        roles = mock(RolConsultaPort.class);
        actual = mock(UsuarioActualPort.class);
        servicio = new UsuarioService(usuarios, roles, mock(PasswordHasherPort.class),
                mock(PasswordGeneratorPort.class), mock(EnviadorCorreoPort.class),
                mock(ApplicationEventPublisher.class), actual,
                mock(com.tienda.backend.shared.application.port.out.RegistroSeguridadPort.class));

        Usuario admin = mock(Usuario.class);
        Usuario supervisor = mock(Usuario.class);
        when(supervisor.estaActivo()).thenReturn(true);
        when(usuarios.findById(ADMIN_ID)).thenReturn(Optional.of(admin));
        when(usuarios.findById(SUPERVISOR_ID)).thenReturn(Optional.of(supervisor));
        when(usuarios.save(any())).thenAnswer(i -> i.getArgument(0));
        when(usuarios.findRolIdsByUsuarioId(ADMIN_ID)).thenReturn(Set.of(ROL_ADMIN));
        when(usuarios.findRolIdsByUsuarioId(SUPERVISOR_ID)).thenReturn(Set.of(ROL_SUPERVISOR));

        when(roles.nombresPermisos(Set.of(ROL_ADMIN)))
                .thenReturn(Set.of("USUARIO_EDITAR", "USUARIO_ASIGNAR_ROLES", "ROL_ASIGNAR_PERMISOS", "VENTA_ANULAR"));
        when(roles.nombresPermisos(Set.of(ROL_SUPERVISOR))).thenReturn(Set.of("USUARIO_EDITAR", "USUARIO_ASIGNAR_ROLES"));
        when(roles.obtenerPorIds(Set.of(ROL_ADMIN))).thenReturn(List.of(new Rol(ROL_ADMIN, Rol.NOMBRE_ADMIN)));
        when(roles.obtenerPorIds(Set.of(ROL_SUPERVISOR))).thenReturn(List.of(new Rol(ROL_SUPERVISOR, "SUPERVISOR")));

        // El usuario actual es el supervisor: solo tiene USUARIO_EDITAR y USUARIO_ASIGNAR_ROLES
        when(actual.tienePermiso(anyString())).thenAnswer(i ->
                Set.of("USUARIO_EDITAR", "USUARIO_ASIGNAR_ROLES").contains(i.<String>getArgument(0)));
        when(actual.nombre()).thenReturn("supervisor");
    }

    @Test
    void noPuedeCambiarElCorreoDeUnAdministrador() {
        assertThatThrownBy(() -> servicio.editar(ADMIN_ID, new EditarUsuarioComando("Admin", "atacante@x.com")))
                .isInstanceOf(AccesoDenegadoException.class);
        verify(usuarios, never()).save(any());
    }

    @Test
    void noPuedeAsignarseElRolAdmin() {
        assertThatThrownBy(() -> servicio.asignarRoles(SUPERVISOR_ID, Set.of(ROL_ADMIN)))
                .isInstanceOf(AccesoDenegadoException.class)
                .hasMessageContaining("ROL_ASIGNAR_PERMISOS");
        verify(usuarios, never()).reemplazarRoles(anyLong(), any(), anyString());
    }

    @Test
    void noPuedeQuitarleRolesNiDesactivarAUnAdministrador() {
        assertThatThrownBy(() -> servicio.asignarRoles(ADMIN_ID, Set.of(ROL_SUPERVISOR)))
                .isInstanceOf(AccesoDenegadoException.class);
        assertThatThrownBy(() -> servicio.desactivar(ADMIN_ID)).isInstanceOf(AccesoDenegadoException.class);
        assertThatThrownBy(() -> servicio.eliminar(ADMIN_ID)).isInstanceOf(AccesoDenegadoException.class);
    }

    @Test
    void puedeAsignarRolesConPermisosQueTiene() {
        servicio.asignarRoles(SUPERVISOR_ID, Set.of(ROL_SUPERVISOR));
        verify(usuarios).reemplazarRoles(eq(SUPERVISOR_ID), eq(Set.of(ROL_SUPERVISOR)), anyString());
    }
}
