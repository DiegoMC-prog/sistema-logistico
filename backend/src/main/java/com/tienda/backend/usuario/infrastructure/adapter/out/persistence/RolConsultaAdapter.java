package com.tienda.backend.usuario.infrastructure.adapter.out.persistence;

import com.tienda.backend.permiso.domain.model.Permiso;
import com.tienda.backend.rol.application.port.out.PermisoConsultaPort;
import com.tienda.backend.rol.application.port.out.RolRepositoryPort;
import com.tienda.backend.rol.domain.model.Rol;
import com.tienda.backend.usuario.application.port.out.RolConsultaPort;
import lombok.RequiredArgsConstructor;
import org.springframework.stereotype.Component;

import java.util.Collection;
import java.util.HashSet;
import java.util.List;
import java.util.Set;
import java.util.stream.Collectors;

@Component
@RequiredArgsConstructor
public class RolConsultaAdapter implements RolConsultaPort {
    private final RolRepositoryPort rolRepositoryPort;
    private final PermisoConsultaPort permisoConsultaPort;

    @Override
    public List<Rol> obtenerPorIds(Collection<Long> rolIds) {
        if (rolIds == null || rolIds.isEmpty()) {
            return List.of();
        }
        return rolRepositoryPort.findAllById(rolIds);
    }

    @Override
    public Set<String> nombresPermisos(Collection<Long> rolIds) {
        if (rolIds == null || rolIds.isEmpty()) {
            return Set.of();
        }
        Set<Long> permisoIds = new HashSet<>();
        rolIds.forEach(rolId -> permisoIds.addAll(rolRepositoryPort.findPermisoIdsByRolId(rolId)));
        return permisoConsultaPort.obtenerPorIds(permisoIds).stream()
                .map(Permiso::getNombre)
                .collect(Collectors.toSet());
    }
}
