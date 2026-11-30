package com.tienda.backend.rol.application.service;

import com.tienda.backend.permiso.domain.model.Permiso;
import com.tienda.backend.rol.application.port.out.PermisoConsultaPort;
import com.tienda.backend.rol.application.port.out.RolRepositoryPort;
import com.tienda.backend.rol.application.port.out.UsuarioConsultaPort;
import com.tienda.backend.rol.domain.model.Rol;
import com.tienda.backend.shared.application.model.TipoEventoSeguridad;
import com.tienda.backend.shared.application.port.out.RegistroSeguridadPort;
import com.tienda.backend.shared.application.port.out.UsuarioActualPort;
import com.tienda.backend.shared.domain.exception.AccesoDenegadoException;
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
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

/** Quien arma roles solo agrega permisos que él mismo tiene. */
class RolServiceEscaladaTest {
    private static final Long ROL = 5L;
    private static final Permiso VENTA_VER = new Permiso(1L, "VENTA_VER", "VENTA", "VER", true, null);
    private static final Permiso ROL_ASIGNAR = new Permiso(2L, "ROL_ASIGNAR_PERMISOS", "ROL", "ASIGNAR_PERMISOS", false, null);
    private static final Permiso USUARIO_ELIMINAR = new Permiso(3L, "USUARIO_ELIMINAR", "USUARIO", "ELIMINAR", true, null);

    private RolRepositoryPort rolesRepo;
    private PermisoConsultaPort permisos;
    private RegistroSeguridadPort registro;
    private RolService servicio;

    @BeforeEach
    void preparar() {
        rolesRepo = mock(RolRepositoryPort.class);
        permisos = mock(PermisoConsultaPort.class);
        UsuarioActualPort actual = mock(UsuarioActualPort.class);
        registro = mock(RegistroSeguridadPort.class);
        servicio = new RolService(rolesRepo, permisos, mock(UsuarioConsultaPort.class),
                mock(ApplicationEventPublisher.class), actual, registro);

        when(rolesRepo.findById(ROL)).thenReturn(Optional.of(new Rol(ROL, "SUPERVISOR")));
        // El rol ya tiene USUARIO_ELIMINAR (lo puso un administrador)
        when(rolesRepo.findPermisoIdsByRolId(ROL)).thenReturn(Set.of(3L));
        when(actual.tienePermiso(anyString())).thenAnswer(i ->
                Set.of("VENTA_VER", "ROL_ASIGNAR_PERMISOS").contains(i.<String>getArgument(0)));
    }

    @Test
    void noPuedeAgregarUnPermisoQueNoTiene() {
        Permiso anular = new Permiso(4L, "VENTA_ANULAR", "VENTA", "ANULAR", true, null);
        when(permisos.obtenerPorIds(Set.of(1L, 4L))).thenReturn(List.of(VENTA_VER, anular));

        assertThatThrownBy(() -> servicio.asignarPermisos(ROL, Set.of(1L, 4L)))
                .isInstanceOf(AccesoDenegadoException.class)
                .hasMessageContaining("VENTA_ANULAR");
        verify(rolesRepo, never()).reemplazarPermisos(anyLong(), any());
    }

    @Test
    void conservaPermisosQueElRolYaTeniaAunqueElUsuarioNoLosTenga() {
        when(permisos.obtenerPorIds(Set.of(1L, 2L, 3L))).thenReturn(List.of(VENTA_VER, ROL_ASIGNAR, USUARIO_ELIMINAR));

        servicio.asignarPermisos(ROL, Set.of(1L, 2L, 3L));

        verify(rolesRepo).reemplazarPermisos(ROL, Set.of(1L, 2L, 3L));
        // El registro de seguridad deja qué se agregó
        verify(registro).registrar(TipoEventoSeguridad.ROL_PERMISOS_CAMBIADOS, "SUPERVISOR",
                "+ROL_ASIGNAR_PERMISOS, +VENTA_VER");
    }
}
