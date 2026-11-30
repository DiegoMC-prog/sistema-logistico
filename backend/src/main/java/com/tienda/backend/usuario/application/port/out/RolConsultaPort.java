package com.tienda.backend.usuario.application.port.out;

import com.tienda.backend.rol.domain.model.Rol;

import java.util.Collection;
import java.util.List;
import java.util.Set;

public interface RolConsultaPort {
    /** Devuelve los roles que existen entre los ids pedidos (los inexistentes simplemente no aparecen). */
    List<Rol> obtenerPorIds(Collection<Long> rolIds);

    /** Nombres de todos los permisos que suman los roles indicados. */
    Set<String> nombresPermisos(Collection<Long> rolIds);
}
