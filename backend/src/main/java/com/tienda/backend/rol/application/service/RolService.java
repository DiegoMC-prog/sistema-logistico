package com.tienda.backend.rol.application.service;

import com.tienda.backend.permiso.domain.exception.PermisoNotFoundException;
import com.tienda.backend.permiso.domain.model.Permiso;
import com.tienda.backend.rol.application.model.RolDetalle;
import com.tienda.backend.rol.application.model.RolFiltro;
import com.tienda.backend.rol.application.port.in.AsignarPermisosRolUseCase;
import com.tienda.backend.rol.application.port.in.CrearRolUseCase;
import com.tienda.backend.rol.application.port.in.EditarRolUseCase;
import com.tienda.backend.rol.application.port.in.EliminarRolUseCase;
import com.tienda.backend.rol.application.port.in.ListarRolUseCase;
import com.tienda.backend.rol.application.port.in.ObtenerRolUseCase;
import com.tienda.backend.rol.application.port.out.PermisoConsultaPort;
import com.tienda.backend.rol.application.port.out.RolRepositoryPort;
import com.tienda.backend.rol.application.port.out.UsuarioConsultaPort;
import com.tienda.backend.rol.domain.exception.RolDeSistemaException;
import com.tienda.backend.rol.domain.exception.RolEnUsoException;
import com.tienda.backend.rol.domain.exception.RolNombreDuplicadoException;
import com.tienda.backend.rol.domain.exception.RolNotFoundException;
import com.tienda.backend.rol.domain.model.Rol;
import com.tienda.backend.shared.application.event.AccesoDeRolModificado;
import com.tienda.backend.shared.application.model.PageResult;
import com.tienda.backend.shared.application.model.TipoEventoSeguridad;
import com.tienda.backend.shared.application.port.out.RegistroSeguridadPort;
import com.tienda.backend.shared.application.port.out.UsuarioActualPort;
import com.tienda.backend.shared.domain.exception.AccesoDenegadoException;
import lombok.RequiredArgsConstructor;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.TreeSet;
import java.util.stream.Collectors;

@Service
@RequiredArgsConstructor
public class RolService implements CrearRolUseCase, EditarRolUseCase, ListarRolUseCase, ObtenerRolUseCase,
        EliminarRolUseCase, AsignarPermisosRolUseCase {

    private final RolRepositoryPort rolRepositoryPort;
    private final PermisoConsultaPort permisoConsultaPort;
    private final UsuarioConsultaPort usuarioConsultaPort;
    private final ApplicationEventPublisher eventos;
    private final UsuarioActualPort usuarioActualPort;
    private final RegistroSeguridadPort registroSeguridad;

    @Override
    @Transactional
    public Rol create(Rol rol) {
        if (rolRepositoryPort.existsByNombre(rol.getNombre())) {
            throw new RolNombreDuplicadoException(rol.getNombre());
        }
        Rol guardado = rolRepositoryPort.save(rol);
        registroSeguridad.registrar(TipoEventoSeguridad.ROL_CREADO, guardado.getNombre(), null);
        return guardado;
    }

    @Override
    @Transactional
    public Rol editar(Long id, Rol datos) {
        Rol existente = buscar(id);
        if (existente.esDeSistema()) {
            throw new RolDeSistemaException(existente.getNombre());
        }
        if (rolRepositoryPort.existsByNombreAndIdNot(datos.getNombre(), id)) {
            throw new RolNombreDuplicadoException(datos.getNombre());
        }

        String nombreAnterior = existente.getNombre();
        existente.editarNombre(datos.getNombre());
        registroSeguridad.registrar(TipoEventoSeguridad.ROL_EDITADO, datos.getNombre(),
                "nombre: " + nombreAnterior + " -> " + datos.getNombre());
        Rol guardado = rolRepositoryPort.save(existente);
        // El nombre del rol viaja dentro del token de sus usuarios.
        eventos.publishEvent(new AccesoDeRolModificado(id));
        return guardado;
    }

    @Override
    @Transactional(readOnly = true)
    public PageResult<Rol> listar(RolFiltro filtro, int page, int size) {
        return rolRepositoryPort.findAll(filtro, PageResult.safePage(page), PageResult.safeSize(size));
    }

    @Override
    @Transactional(readOnly = true)
    public RolDetalle obtener(Long id) {
        Rol rol = buscar(id);
        Set<Long> permisoIds = rolRepositoryPort.findPermisoIdsByRolId(id);
        return new RolDetalle(rol, permisoConsultaPort.obtenerPorIds(permisoIds));
    }

    @Override
    @Transactional
    public void eliminar(Long id) {
        Rol rol = buscar(id);
        if (rol.esDeSistema()) {
            throw new RolDeSistemaException(rol.getNombre());
        }
        if (usuarioConsultaPort.existeUsuarioConRol(id)) {
            throw new RolEnUsoException(rol.getNombre());
        }
        rolRepositoryPort.deleteById(id);
        registroSeguridad.registrar(TipoEventoSeguridad.ROL_ELIMINADO, rol.getNombre(), null);
    }

    @Override
    @Transactional
    public RolDetalle asignarPermisos(Long rolId, Set<Long> permisoIds) {
        Rol rol = buscar(rolId);
        if (rol.esDeSistema()) {
            throw new RolDeSistemaException(rol.getNombre());
        }

        Set<Long> solicitados = permisoIds == null ? Set.of() : permisoIds;
        List<Permiso> permisos = permisoConsultaPort.obtenerPorIds(solicitados);

        if (permisos.size() != solicitados.size()) {
            Set<Long> faltantes = new HashSet<>(solicitados);
            permisos.forEach(p -> faltantes.remove(p.getId()));
            throw new PermisoNotFoundException(faltantes);
        }

        // Solo se agregan permisos que uno mismo tiene: si no, quien arma roles se daría cualquier permiso a sí mismo
        Set<Long> actuales = rolRepositoryPort.findPermisoIdsByRolId(rolId);
        Set<String> sinPermiso = permisos.stream()
                .filter(p -> !actuales.contains(p.getId()))
                .map(Permiso::getNombre)
                .filter(nombre -> !usuarioActualPort.tienePermiso(nombre))
                .collect(Collectors.toCollection(TreeSet::new));
        if (!sinPermiso.isEmpty()) {
            throw new AccesoDenegadoException(
                    "No puede agregar permisos que usted no tiene: " + String.join(", ", sinPermiso));
        }

        rolRepositoryPort.reemplazarPermisos(rolId, solicitados);
        registroSeguridad.registrar(TipoEventoSeguridad.ROL_PERMISOS_CAMBIADOS, rol.getNombre(),
                cambiosDePermisos(actuales, permisos));
        // Los permisos viajan dentro del token: los tokens de todos los usuarios del rol dejan de ser válidos.
        eventos.publishEvent(new AccesoDeRolModificado(rolId));
        return new RolDetalle(rol, permisos);
    }

    /** Lo que se agregó (+) y lo que se quitó (-), p. ej. "+VENTA_VER, -VENTA_ANULAR". */
    private String cambiosDePermisos(Set<Long> antes, List<Permiso> despues) {
        Set<Long> idsDespues = despues.stream().map(Permiso::getId).collect(Collectors.toSet());
        Set<Long> quitadosIds = new HashSet<>(antes);
        quitadosIds.removeAll(idsDespues);
        List<String> cambios = new ArrayList<>();
        despues.stream().filter(p -> !antes.contains(p.getId())).map(p -> "+" + p.getNombre()).sorted()
                .forEach(cambios::add);
        if (!quitadosIds.isEmpty()) {
            permisoConsultaPort.obtenerPorIds(quitadosIds).stream().map(p -> "-" + p.getNombre()).sorted()
                    .forEach(cambios::add);
        }
        return cambios.isEmpty() ? "sin cambios" : String.join(", ", cambios);
    }

    private Rol buscar(Long id) {
        return rolRepositoryPort.findById(id).orElseThrow(() -> new RolNotFoundException(id));
    }
}
