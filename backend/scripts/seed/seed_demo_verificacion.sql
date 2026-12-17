-- Comprobaciones de la semilla de demostracion (seed_demo.sql). Todas deben decir OK.
WITH kardex AS (
    -- stock que deberia tener cada (deposito, lote) segun los movimientos registrados
    SELECT x.dep, x.lote_id, sum(x.cant) AS stock
    FROM (SELECT m.deposito_destino_id AS dep, d.lote_id, d.cantidad AS cant
          FROM movimiento_inventario_detalle d JOIN movimientos_inventarios m ON m.id = d.movimiento_id
          WHERE m.deposito_destino_id IS NOT NULL
          UNION ALL
          SELECT m.deposito_origen_id, d.lote_id, -d.cantidad
          FROM movimiento_inventario_detalle d JOIN movimientos_inventarios m ON m.id = d.movimiento_id
          WHERE m.deposito_origen_id IS NOT NULL) x
    GROUP BY x.dep, x.lote_id
),
checks AS (
    SELECT 1 AS n, 'Usuarios: 10, un solo ADMIN' AS chequeo,
           (SELECT count(*) FROM usuarios) = 10
           AND (SELECT count(*) FROM usuario_rol ur JOIN roles r ON r.id = ur.rol_id WHERE r.nombre = 'ADMIN') = 1 AS ok,
           (SELECT count(*) FROM usuarios)::text AS detalle
    UNION ALL
    SELECT 2, 'Todos los usuarios tienen rol', NOT EXISTS (SELECT 1 FROM usuarios u WHERE NOT EXISTS
               (SELECT 1 FROM usuario_rol ur WHERE ur.usuario_id = u.id)), ''
    UNION ALL
    SELECT 3, 'Categorias: 30 con Galletas, Panetones y Chocolates',
           (SELECT count(*) FROM categorias) = 30
           AND (SELECT count(*) FROM categorias WHERE nombre IN ('Galletas', 'Panetones', 'Chocolates')) = 3,
           (SELECT count(*) FROM categorias)::text
    UNION ALL
    SELECT 4, 'Productos: 1000', (SELECT count(*) FROM productos) = 1000, (SELECT count(*) FROM productos)::text
    UNION ALL
    SELECT 5, 'Cada producto tiene una sola presentacion base',
           NOT EXISTS (SELECT 1 FROM productos p WHERE (SELECT count(*) FROM presentaciones_producto pp
                       WHERE pp.producto_id = p.id AND pp.es_unidad_base) <> 1),
           (SELECT count(*) FROM presentaciones_producto)::text || ' presentaciones'
    UNION ALL
    SELECT 6, 'Cada presentacion tiene precio general',
           NOT EXISTS (SELECT 1 FROM presentaciones_producto pp WHERE NOT EXISTS
                       (SELECT 1 FROM precios_presentacion x WHERE x.presentacion_id = pp.id AND x.tipo_cliente_id IS NULL)),
           (SELECT count(*) FROM precios_presentacion)::text || ' precios'
    UNION ALL
    SELECT 7, 'Depositos: Tienda, Deposito 1 y Deposito 2; una caja en la Tienda',
           (SELECT count(*) FROM depositos) = 3 AND (SELECT count(*) FROM cajas) = 1
           AND EXISTS (SELECT 1 FROM cajas c JOIN depositos d ON d.id = c.deposito_id WHERE d.nombre = 'Tienda'), ''
    UNION ALL
    SELECT 8, 'Proveedores: 20 con Soalpro, Ferrari y Ceibo',
           (SELECT count(*) FROM proveedores) = 20
           AND (SELECT count(*) FROM proveedores WHERE nombre_empresa IN ('Soalpro', 'Ferrari', 'Ceibo')) = 3, ''
    UNION ALL
    SELECT 9, 'Clientes: 400, con credito ~20 %', (SELECT count(*) FROM clientes) = 400,
           (SELECT count(*) FROM clientes WHERE credito_habilitado)::text || ' con credito'
    UNION ALL
    SELECT 10, 'Parametros de reorden para cada producto activo',
           NOT EXISTS (SELECT 1 FROM productos p WHERE p.estado = 'ACTIVO'
                       AND NOT EXISTS (SELECT 1 FROM parametros_reorden r WHERE r.producto_id = p.id)), ''
    UNION ALL
    SELECT 11, 'Ventas desde hace mas de 90 dias hasta hoy',
           (SELECT min(fecha_venta)::date FROM ventas) <= current_date - 90
           AND (SELECT max(fecha_venta)::date FROM ventas) >= current_date - 1,
           (SELECT min(fecha_venta)::date || ' a ' || max(fecha_venta)::date || ', ' || count(*) || ' ventas' FROM ventas)
    UNION ALL
    SELECT 12, 'Total de cada venta = suma de sus lineas',
           NOT EXISTS (SELECT 1 FROM ventas v WHERE v.total <> (SELECT sum(d.subtotal) FROM venta_detalle d WHERE d.venta_id = v.id)), ''
    UNION ALL
    SELECT 13, 'Total de cada venta = suma de sus pagos',
           NOT EXISTS (SELECT 1 FROM ventas v WHERE v.total <> (SELECT sum(p.monto) FROM venta_pagos p WHERE p.venta_id = v.id)), ''
    UNION ALL
    SELECT 14, 'Cada linea de venta sale de un lote con su costo',
           NOT EXISTS (SELECT 1 FROM venta_detalle d WHERE NOT EXISTS (SELECT 1 FROM venta_detalle_lote x WHERE x.venta_detalle_id = d.id)), ''
    UNION ALL
    SELECT 15, 'Stock de cada lote = kardex (entradas - salidas)',
           NOT EXISTS (SELECT 1 FROM inventarios i LEFT JOIN kardex k ON k.dep = i.deposito_id AND k.lote_id = i.lote_id
                       WHERE i.stock_actual <> COALESCE(k.stock, 0))
           AND NOT EXISTS (SELECT 1 FROM kardex k LEFT JOIN inventarios i ON i.deposito_id = k.dep AND i.lote_id = k.lote_id
                           WHERE i.id IS NULL AND k.stock <> 0), ''
    UNION ALL
    SELECT 16, 'Stock en los tres depositos',
           (SELECT count(DISTINCT deposito_id) FROM inventarios WHERE stock_actual > 0) = 3, ''
    UNION ALL
    SELECT 17, 'Ningun turno abierto (la caja queda libre)',
           NOT EXISTS (SELECT 1 FROM turnos_caja WHERE estado = 'ABIERTO'),
           (SELECT count(*) FROM turnos_caja)::text || ' turnos'
    UNION ALL
    SELECT 18, 'Saldo de credito de cada cliente dentro de su limite',
           NOT EXISTS (SELECT 1 FROM clientes c WHERE (SELECT COALESCE(sum(saldo), 0) FROM cuentas_por_cobrar x
                       WHERE x.cliente_id = c.id AND x.estado = 'PENDIENTE') > c.limite_credito), ''
    UNION ALL
    SELECT 19, 'Pedido ENVIADO de Panetón Clásico Ferrari 900g sin recibir',
           EXISTS (SELECT 1 FROM pedidos_proveedor pp JOIN pedido_proveedor_detalle d ON d.pedido_id = pp.id
                   JOIN productos p ON p.id = d.producto_id
                   WHERE pp.estado = 'ENVIADO' AND p.nombre = 'Panetón Clásico Ferrari 900g' AND d.cantidad_recibida = 0), ''
    UNION ALL
    -- La recepcion en vivo del pedido agrega otro lote: con eso el POS ya tiene dos para elegir por vencimiento
    SELECT 20, 'El panetón de la demo tiene stock en la Tienda y varios lotes en su historia',
           (SELECT COALESCE(sum(i.stock_actual), 0) FROM inventarios i JOIN lotes l ON l.id = i.lote_id
            JOIN productos p ON p.id = l.producto_id JOIN depositos d ON d.id = i.deposito_id
            WHERE p.nombre = 'Panetón Clásico Ferrari 900g' AND d.nombre = 'Tienda') >= 10
           AND (SELECT count(*) FROM lotes l JOIN productos p ON p.id = l.producto_id
                WHERE p.nombre = 'Panetón Clásico Ferrari 900g') >= 2,
           (SELECT count(*) FROM lotes l JOIN productos p ON p.id = l.producto_id
            WHERE p.nombre = 'Panetón Clásico Ferrari 900g')::text || ' lotes'
    UNION ALL
    SELECT 21, 'Hay lotes por vencer en los proximos 30 dias',
           EXISTS (SELECT 1 FROM inventarios i JOIN lotes l ON l.id = i.lote_id
                   WHERE i.stock_actual > 0 AND l.fecha_vencimiento BETWEEN current_date AND current_date + 30), ''
    UNION ALL
    SELECT 22, 'Hay productos con stock bajo el minimo',
           EXISTS (SELECT 1 FROM productos p WHERE p.estado = 'ACTIVO' AND p.stock_minimo >
                   (SELECT COALESCE(sum(i.stock_actual), 0) FROM inventarios i JOIN lotes l ON l.id = i.lote_id
                    WHERE l.producto_id = p.id)), ''
)
SELECT n, chequeo, CASE WHEN ok THEN 'OK' ELSE 'FALLA' END AS resultado, detalle FROM checks ORDER BY n;
