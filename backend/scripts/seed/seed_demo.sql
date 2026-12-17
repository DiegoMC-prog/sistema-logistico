-- ============================================================================
-- SEMILLA DE DEMOSTRACION: catalogo completo y ~100 dias de operacion hasta hoy.
--
-- Se ejecuta a mano (psql, DBeaver) sobre una base NUEVA cuyo nombre contenga "demo" (p. ej. tienda_db_demo),
-- creada SOLO con las migraciones: el backend arrancado SIN SPRING_PROFILES_ACTIVE=seed. La base debe estar vacia
-- (sin productos). Despues reinicie el backend: al arrancar genera las alertas y calcula las sugerencias de reorden
-- (esta semilla borra el calculo vacio que hizo el primer arranque).
--
-- Crea:
--   10 usuarios (admin + 2 cajeros, 2 vendedores, 2 de compras, 1 supervisor de caja, 2 encargados de sucursal)
--   30 categorias (entre ellas Galletas, Panetones y Chocolates), 9 unidades de medida, ~1000 productos con su
--   presentacion base y, en ~70 %, una presentacion mayor (caja, display, paquete, fardo) con codigo de barras
--   3 depositos (Tienda, Deposito 1, Deposito 2), 1 caja en la Tienda, 20 proveedores (Soalpro, Ferrari y Ceibo
--   entre ellos), 400 clientes, precios por presentacion y por tipo de cliente, parametros de reorden por producto.
--
-- Simula dia por dia (hoy - p_dias .. hoy): un turno de caja por dia, ventas FEFO sobre lotes reales con costo,
-- temporada navidena (panetones, chocolates, galletas), pagos en efectivo, tarjeta, QR, transferencia y credito
-- (respetando el limite del cliente), abonos, anulaciones, devoluciones, pedidos a proveedor con lead time y alza de
-- costo (Ferrari y Ceibo suben en el ultimo mes), recepciones que crean lotes, traslados de los depositos a la
-- Tienda y bajas por vencimiento. Todos los turnos quedan cerrados, para poder abrir uno en la demostracion.
-- Al final deja un pedido ENVIADO de panetones de Ferrari sin recibir (paso de recepcion de la demo).
--
-- Contrasena de todos los usuarios: Admin#2026 (tambien admin, ya sin marcar como temporal).
-- Es determinista: misma fecha de ejecucion = mismos datos. Al terminar, ejecute seed_demo_verificacion.sql.
-- ============================================================================

CREATE OR REPLACE FUNCTION pg_temp.randn() RETURNS double precision LANGUAGE sql AS
$$ SELECT sqrt(-2 * ln(1 - random())) * cos(2 * pi() * random()) $$;

-- Numero pseudoaleatorio estable en [0, 1) a partir de un texto (no depende del orden de las filas)
CREATE OR REPLACE FUNCTION pg_temp.h(p text) RETURNS numeric LANGUAGE sql IMMUTABLE AS
$$ SELECT (('x' || substr(md5(p), 1, 8))::bit(32)::bigint & 2147483647) / 2147483648.0 $$;

-- Tamano de una presentacion en una escala comun (g, ml o unidades) para escalar el costo entre tamanos
CREATE OR REPLACE FUNCTION pg_temp.magnitud(t text) RETURNS numeric LANGUAGE sql IMMUTABLE AS
$$ SELECT CASE
       WHEN t ~ '^[0-9.]+kg$' THEN replace(t, 'kg', '')::numeric * 1000
       WHEN t ~ '^[0-9.]+g$'  THEN replace(t, 'g', '')::numeric
       WHEN t ~ '^[0-9.]+ml$' THEN replace(t, 'ml', '')::numeric
       WHEN t ~ '^[0-9.]+l$'  THEN replace(t, 'l', '')::numeric * 1000
       WHEN t ~ '^x[0-9]+$'   THEN substr(t, 2)::numeric
       WHEN t = 'Paquete Grande' THEN 2.5
       ELSE 1 END $$;

-- Multiplicador de demanda por temporada (la campana navidena)
CREATE OR REPLACE FUNCTION pg_temp.temporada(p_cat text, p_d date) RETURNS numeric LANGUAGE sql IMMUTABLE AS
$$ SELECT (CASE p_cat
       WHEN 'Panetones' THEN CASE WHEN extract(month FROM p_d) = 12 AND extract(day FROM p_d) <= 25 THEN 3.0
                                  WHEN extract(month FROM p_d) = 12 THEN 1.2
                                  WHEN extract(month FROM p_d) = 11 THEN 1.4
                                  WHEN extract(month FROM p_d) = 10 THEN 0.5 ELSE 0.3 END
       WHEN 'Chocolates' THEN CASE extract(month FROM p_d) WHEN 12 THEN 1.8 WHEN 11 THEN 1.2 ELSE 1 END
       WHEN 'Galletas' THEN CASE extract(month FROM p_d) WHEN 12 THEN 1.4 ELSE 1 END
       WHEN 'Cervezas y Licores' THEN CASE extract(month FROM p_d) WHEN 12 THEN 1.4 ELSE 1 END
       ELSE 1 END)::numeric $$;

-- UPDATE primero: un INSERT con delta negativo violaria el CHECK antes de resolver el conflicto
CREATE OR REPLACE FUNCTION pg_temp.stock(p_dep bigint, p_lote bigint, p_delta numeric, p_ts timestamp)
RETURNS void LANGUAGE plpgsql AS $f$
BEGIN
    UPDATE inventarios SET stock_actual = stock_actual + p_delta, updated_at = p_ts
    WHERE deposito_id = p_dep AND lote_id = p_lote AND deleted_at IS NULL;
    IF NOT FOUND THEN
        INSERT INTO inventarios (deposito_id, lote_id, stock_actual, created_by, updated_by, created_at, updated_at)
        VALUES (p_dep, p_lote, p_delta, 'admin', 'admin', p_ts, p_ts);
    END IF;
END
$f$;

DO $demo$
DECLARE
    -- ------------------------------------------------------------------ parametros
    p_dias    int := 100;              -- dias de historia (el motor de reorden pide 90 desde la primera venta)
    p_ventas  int := 11000;            -- ventas a generar en todo el periodo (hoy cuenta solo lo transcurrido)
    p_semilla double precision := 0.1712;
    p_prob_credito numeric := 0.04;    -- ventas a credito
    p_prob_cliente numeric := 0.15;    -- ventas con cliente registrado (contado)
    p_prob_anulada numeric := 0.006;
    p_prob_devolucion numeric := 0.010;
    p_prob_caja numeric := 0.45;       -- dias con un ingreso o egreso de caja
    c_hash CONSTANT text := '$2a$10$T8UudTC9A/EMPgdnXHRO9eJLeTFuC9hrdqaRGLymJGUCdb.1B8fJ6';   -- Admin#2026
    c_demo CONSTANT text := 'Panetón Clásico Ferrari 900g';

    -- ------------------------------------------------------------------ catalogos
    v_tienda bigint; v_d1 bigint; v_d2 bigint; v_caja bigint; v_admin bigint;
    v_cajeros bigint[]; v_supervisor bigint; v_repos bigint[]; v_compras text[];
    t_gen bigint; t_frec bigint; t_may bigint;
    v_credit_clients bigint[]; v_reg_clients bigint[];
    m_efe bigint; m_tar bigint; m_cre bigint; m_trf bigint; m_qr bigint;
    v_demo_pid bigint; v_ferrari bigint;
    v_ini timestamp; v_lim timestamp := localtimestamp - interval '10 minutes';

    -- ------------------------------------------------------------------ estado de la simulacion
    k int; i int; s int; l int; n int;
    d date; t timestamp; t_ini timestamp; t_fin timestamp;
    v_total_w numeric; v_frac numeric; v_n_dia int; v_maxcum numeric; v_idx int;
    v_turno bigint; v_user bigint; v_username text;
    v_cliente bigint; v_tipo bigint; v_credito boolean; v_numero text; v_venta bigint;
    v_n_lineas int; v_pid bigint; v_factor numeric; v_pres bigint; v_qty numeric; v_need numeric; v_avail numeric;
    v_price numeric; v_take numeric; v_rem numeric; v_line_desc numeric; v_vdet bigint;
    v_sub numeric; v_desc numeric; v_total numeric; v_recibido numeric; v_vuelto numeric; v_cred numeric;
    v_usados bigint[]; v_intentos int; v_x numeric; v_mov bigint; v_metodo bigint; v_u numeric;
    v_first_det bigint; v_first_lote bigint; v_first_sub numeric; v_first_qty numeric; v_first_factor numeric;
    v_anulada boolean; v_dev bigint; v_ped bigint; v_det bigint; v_rec bigint; v_lote bigint;
    v_lt int; v_cant numeric; v_saldo numeric; v_limite numeric; v_tr1 bigint; v_tr2 bigint;
    v_cli bigint; v_debt numeric; v_amt numeric; v_restante numeric; v_aplicado numeric; v_abono bigint;
    v_att int; v_prov bigint;
    n_quiebres int := 0; n_ventas int := 0; n_anul int := 0; n_dev int := 0; n_cred int := 0; n_abonos int := 0;
    n_pedidos int := 0; n_mermas int := 0; n_traslados int := 0;
    r record; lt record; pr record; ln record;
BEGIN
    IF current_database() NOT LIKE '%demo%' THEN
        RAISE EXCEPTION 'Ejecute esta semilla solo en una base cuyo nombre contenga "demo" (actual: %)', current_database();
    END IF;
    IF EXISTS (SELECT 1 FROM productos) OR EXISTS (SELECT 1 FROM ventas) THEN
        RAISE EXCEPTION 'La base ya tiene datos: esta semilla necesita una base recien creada solo con las migraciones.';
    END IF;
    SELECT id INTO v_admin FROM usuarios WHERE username = 'admin';
    IF v_admin IS NULL THEN RAISE EXCEPTION 'Falta el usuario admin de la migracion V1.'; END IF;

    -- El backend, al arrancar sobre la base vacia, ya hizo un calculo de reorden sin productos. Se borra para que
    -- al reiniciarlo calcule de nuevo con estos datos (solo recalcula al arrancar si no hay ningun calculo).
    DELETE FROM sugerencias_reorden;
    DELETE FROM calculos_reorden;
    DELETE FROM alertas;

    PERFORM setseed(p_semilla);
    v_ini := (current_date - (p_dias + 8)) + time '09:00';

    -- ================================================================== A. usuarios y roles
    UPDATE usuarios SET password_temporal = FALSE, updated_at = v_ini WHERE id = v_admin;

    INSERT INTO roles (nombre, created_by, updated_by, created_at, updated_at) VALUES
        ('SUPERVISOR DE CAJA', 'admin', 'admin', v_ini, v_ini),
        ('ENCARGADO DE SUCURSAL', 'admin', 'admin', v_ini, v_ini);
    INSERT INTO rol_permiso (rol_id, permiso_id)
    SELECT r2.id, p.id FROM roles r2
    JOIN permisos p ON p.nombre IN ('CAJA_ABRIR', 'CAJA_CERRAR', 'CAJA_MOVIMIENTO', 'CAJA_SUPERVISAR',
                                    'VENTA_VER', 'VENTA_CREAR', 'VENTA_ANULAR', 'VENTA_DEVOLVER',
                                    'VENTA_PRECIO_MODIFICAR', 'REPORTE_VENTAS', 'REPORTE_CAJA',
                                    'CREDITO_GESTIONAR', 'INVENTARIO_VER', 'CLIENTE_CREAR', 'CLIENTE_EDITAR')
    WHERE r2.nombre = 'SUPERVISOR DE CAJA' AND p.deleted_at IS NULL;
    -- Encargado de sucursal: todo menos administrar usuarios y roles
    INSERT INTO rol_permiso (rol_id, permiso_id)
    SELECT r2.id, p.id FROM roles r2 CROSS JOIN permisos p
    WHERE r2.nombre = 'ENCARGADO DE SUCURSAL' AND p.modulo NOT IN ('USUARIO', 'ROL') AND p.deleted_at IS NULL;

    CREATE TEMP TABLE us_def (username text, nombre text, rol text) ON COMMIT DROP;
    INSERT INTO us_def VALUES
        ('cajero01', 'María Elena Quispe Mamani', 'CAJERO'),
        ('cajero02', 'Juan Carlos Choque Flores', 'CAJERO'),
        ('vendedor01', 'Rosa Condori Apaza', 'VENDEDOR'),
        ('vendedor02', 'Luis Fernando Gutiérrez Rojas', 'VENDEDOR'),
        ('compras01', 'Ana Lucía Vargas Soria', 'ENCARGADO_COMPRAS'),
        ('compras02', 'Marco Antonio Limachi Ticona', 'ENCARGADO_COMPRAS'),
        ('supervisor01', 'Patricia Mendoza Callisaya', 'SUPERVISOR DE CAJA'),
        ('encargado01', 'Jorge Alberto Rivera Paz', 'ENCARGADO DE SUCURSAL'),
        ('encargado02', 'Carla Fernández Aruquipa', 'ENCARGADO DE SUCURSAL');
    INSERT INTO usuarios (username, nombre, email, password, password_temporal, estado, created_by, updated_by,
                          created_at, updated_at)
    SELECT username, nombre, username || '@tienda.local', c_hash, FALSE, 'ACTIVO', 'admin', 'admin', v_ini, v_ini
    FROM us_def ORDER BY username;
    INSERT INTO usuario_rol (usuario_id, rol_id, assigned_by, assigned_at)
    SELECT u.id, r2.id, 'admin', v_ini
    FROM us_def x JOIN usuarios u ON u.username = x.username JOIN roles r2 ON r2.nombre = x.rol AND r2.deleted_at IS NULL;
    IF (SELECT count(*) FROM usuario_rol ur JOIN usuarios u ON u.id = ur.usuario_id JOIN us_def x ON x.username = u.username) <> 9 THEN
        RAISE EXCEPTION 'No se encontraron todos los roles (CAJERO, VENDEDOR, ENCARGADO_COMPRAS...): ¿faltan migraciones?';
    END IF;

    SELECT array_agg(id ORDER BY username) INTO v_cajeros FROM usuarios WHERE username LIKE 'cajero%';
    SELECT id INTO v_supervisor FROM usuarios WHERE username = 'supervisor01';
    SELECT array_agg(id ORDER BY username) INTO v_repos FROM usuarios WHERE username LIKE 'vendedor%';
    v_compras := ARRAY['compras01', 'compras02'];

    -- ================================================================== B. unidades, categorias, depositos, caja
    INSERT INTO unidades_medida (nombre, abreviatura, created_by, updated_by, created_at, updated_at)
    SELECT x.n, x.a, 'admin', 'admin', v_ini, v_ini
    FROM (VALUES ('Unidad', 'und'), ('Kilogramo', 'kg'), ('Caja x6', 'cj6'), ('Caja x12', 'cj12'), ('Caja x24', 'cj24'),
                 ('Paquete x6', 'pq6'), ('Display x12', 'dsp12'), ('Display x24', 'dsp24'), ('Fardo x12', 'fd12')) x(n, a);

    -- Definicion del catalogo: cada producto = tipo + marca + tamano. Un tipo con sufijo :ml o :u usa esa lista de
    -- tamanos (por defecto la de gramos). prov = proveedor principal; dep = deposito donde se recibe la mercaderia.
    CREATE TEMP TABLE cat_def (
        orden int, nombre text, cuota int, base text, alt text, alt_factor numeric, perecedero boolean,
        vida_min int, vida_max int, costo_min numeric, costo_max numeric, prov text, dep text,
        tipos text[], marcas text[], tam_g text[], tam_ml text[], tam_u text[]) ON COMMIT DROP;
    INSERT INTO cat_def VALUES
    (1, 'Galletas', 50, 'und', 'dsp12', 12, TRUE, 150, 300, 1.0, 2.5, 'Soalpro', 'T',
     ARRAY['Galleta de Soda', 'Galleta Rellena de Vainilla', 'Galleta Rellena de Chocolate', 'Galleta de Agua',
           'Galleta Integral', 'Galleta de Avena', 'Galleta Wafer de Frutilla', 'Galleta Wafer de Chocolate',
           'Galleta María', 'Galleta de Coco'],
     ARRAY['Ferrari', 'Soalpro', 'La Abuela', 'Dulce Hogar', 'Crocante'], ARRAY['100g', '200g', '400g'], NULL, NULL),
    (2, 'Panetones', 30, 'und', 'cj6', 6, TRUE, 120, 180, 14, 22, 'Ferrari', 'T',
     ARRAY['Panetón Clásico', 'Panetón con Chispas de Chocolate', 'Panetón de Frutas', 'Panetón Light',
           'Panetón Relleno de Manjar', 'Panetón de Chocolate'],
     ARRAY['Ferrari', 'Soalpro', 'La Abuela', 'Navideño'], ARRAY['500g', '900g'], NULL, NULL),
    (3, 'Chocolates', 45, 'und', 'dsp24', 24, TRUE, 240, 360, 1.5, 4, 'Ceibo', 'T',
     ARRAY['Chocolate con Leche', 'Chocolate Amargo 70%', 'Chocolate Blanco', 'Chocolate con Almendras',
           'Chocolate con Castaña', 'Bombones Surtidos', 'Chocolate para Taza', 'Cacao en Polvo'],
     ARRAY['Ceibo', 'Ferrari', 'Andino', 'Dulce Hogar', 'Cacao Real'], ARRAY['30g', '100g', '250g'], NULL, NULL),
    (4, 'Arroz y Granos', 40, 'und', 'fd12', 12, FALSE, NULL, NULL, 6, 12, 'Molinera Santa Cruz', 'D1',
     ARRAY['Arroz Grano de Oro', 'Arroz Integral', 'Arroz Popular', 'Quinua Real', 'Maíz Pelado', 'Trigo Pelado',
           'Lenteja', 'Frijol Rojo'],
     ARRAY['Valle Alto', 'Don Pedro', 'Campo Verde', 'Del Oriente'], ARRAY['1kg', '5kg'], NULL, NULL),
    (5, 'Harinas y Azúcar', 36, 'und', 'fd12', 12, FALSE, NULL, NULL, 5, 9, 'Molinera Santa Cruz', 'D1',
     ARRAY['Harina de Trigo', 'Harina Integral', 'Harina de Maíz', 'Harina de Plátano', 'Azúcar Blanca',
           'Azúcar Morena', 'Sémola'],
     ARRAY['Molinera', 'Don Pedro', 'Campo Verde', 'Del Oriente'], ARRAY['1kg', '5kg'], NULL, NULL),
    (6, 'Pastas', 44, 'und', 'cj24', 24, FALSE, NULL, NULL, 3.5, 6, 'Soalpro', 'D1',
     ARRAY['Fideo Espagueti', 'Fideo Tallarín', 'Fideo Codito', 'Fideo Tornillo', 'Fideo Cabello de Ángel',
           'Fideo Corbata', 'Lasaña'],
     ARRAY['Soalpro', 'Don Pedro', 'La Italiana', 'Campo Verde'], ARRAY['400g', '1kg'], NULL, NULL),
    (7, 'Aceites', 36, 'und', 'cj12', 12, FALSE, NULL, NULL, 7, 16, 'Aceites del Oriente', 'D1',
     ARRAY['Aceite Vegetal:ml', 'Aceite de Girasol:ml', 'Aceite de Soya:ml', 'Aceite de Oliva:ml', 'Manteca Vegetal'],
     ARRAY['Fino', 'Del Oriente', 'Campo Verde', 'Sabrosa'], ARRAY['500g', '1kg'], ARRAY['500ml', '1l', '5l'], NULL),
    (8, 'Lácteos', 40, 'und', 'cj12', 12, TRUE, 10, 25, 1.5, 3, 'Lácteos del Valle', 'T',
     ARRAY['Leche Entera:ml', 'Leche Deslactosada:ml', 'Leche Chocolatada:ml', 'Yogurt Natural:ml',
           'Yogurt de Frutilla:ml', 'Yogurt de Durazno:ml'],
     ARRAY['Vaquita', 'La Pradera', 'Andina Láctea', 'Del Valle'], NULL, ARRAY['200ml', '1l'], NULL),
    (9, 'Quesos y Embutidos', 36, 'und', NULL, NULL, TRUE, 15, 45, 8, 18, 'Lácteos del Valle', 'T',
     ARRAY['Queso Fresco', 'Queso Mozzarella', 'Queso Gouda', 'Mantequilla', 'Jamón Cocido', 'Salchicha Viena',
           'Mortadela', 'Chorizo Parrillero'],
     ARRAY['Don Lucho', 'La Pradera', 'Vaquita', 'Andina'], ARRAY['200g', '500g'], NULL, NULL),
    (10, 'Carnes', 16, 'kg', NULL, NULL, TRUE, 7, 12, 25, 60, 'Frigorífico Altiplano', 'T',
     ARRAY['Carne Molida de Res', 'Lomo de Res', 'Costilla de Res', 'Chuleta de Cerdo', 'Pierna de Cerdo',
           'Pechuga de Pollo', 'Pollo Entero', 'Alitas de Pollo', 'Filete de Pescado', 'Trucha'],
     ARRAY['Premium', 'Económico'], NULL, NULL, NULL),
    (11, 'Frutas', 20, 'kg', NULL, NULL, TRUE, 5, 12, 5, 16, 'Agrofresco Rodríguez', 'T',
     ARRAY['Manzana Roja', 'Manzana Verde', 'Banano', 'Naranja', 'Mandarina', 'Uva', 'Papaya', 'Piña', 'Durazno',
           'Frutilla', 'Limón', 'Sandía'],
     ARRAY['de Primera', 'de Segunda'], NULL, NULL, NULL),
    (12, 'Verduras', 20, 'kg', NULL, NULL, TRUE, 5, 15, 3, 12, 'Agrofresco Rodríguez', 'T',
     ARRAY['Tomate', 'Cebolla', 'Papa Holandesa', 'Papa Imilla', 'Zanahoria', 'Lechuga', 'Pimentón', 'Zapallo',
           'Brócoli', 'Ajo', 'Locoto', 'Arveja'],
     ARRAY['de Primera', 'de Segunda'], NULL, NULL, NULL),
    (13, 'Panadería', 24, 'und', NULL, NULL, TRUE, 7, 12, 6, 12, 'Panificadora San Miguel', 'T',
     ARRAY['Pan de Molde Blanco', 'Pan de Molde Integral', 'Pan de Hamburguesa', 'Pan de Hot Dog', 'Tostadas',
           'Pan con Semillas'],
     ARRAY['San Miguel', 'La Abuela', 'Don Pedro', 'Soalpro'], ARRAY['400g', '600g'], NULL, NULL),
    (14, 'Bebidas Gaseosas', 40, 'und', 'pq6', 6, FALSE, NULL, NULL, 2.5, 4, 'Embotelladora Cascada', 'D1',
     ARRAY['Gaseosa Cola:ml', 'Gaseosa Naranja:ml', 'Gaseosa Limón:ml', 'Gaseosa Guaraná:ml', 'Gaseosa Piña:ml'],
     ARRAY['Cascada', 'Burbuja', 'Refresko', 'Tropical'], NULL, ARRAY['500ml', '2l', '3l'], NULL),
    (15, 'Aguas y Jugos', 36, 'und', 'cj12', 12, FALSE, NULL, NULL, 2, 4.5, 'Embotelladora Cascada', 'D1',
     ARRAY['Agua sin Gas:ml', 'Agua con Gas:ml', 'Jugo de Naranja:ml', 'Jugo de Durazno:ml', 'Néctar de Mango:ml',
           'Refresco de Mocochinchi:ml', 'Jugo de Manzana:ml'],
     ARRAY['Cascada', 'Vital', 'Fresquito', 'Del Valle'], NULL, ARRAY['500ml', '2l'], NULL),
    (16, 'Cervezas y Licores', 30, 'und', 'cj12', 12, FALSE, NULL, NULL, 6, 12, 'Distribuidora Los Andes', 'D1',
     ARRAY['Cerveza Rubia:ml', 'Cerveza Negra:ml', 'Cerveza Artesanal:ml', 'Vino Tinto:ml', 'Vino Blanco:ml',
           'Singani:ml', 'Ron Añejo:ml'],
     ARRAY['Altiplano', 'Cumbre', 'Tarija Real', 'Los Andes'], NULL, ARRAY['355ml', '750ml'], NULL),
    (17, 'Café e Infusiones', 36, 'und', 'cj12', 12, FALSE, NULL, NULL, 5, 15, 'Comercial Valle Alto', 'T',
     ARRAY['Café Molido', 'Café Instantáneo', 'Café en Grano', 'Té Negro:u', 'Té Verde:u', 'Mate de Coca:u',
           'Manzanilla:u', 'Anís:u'],
     ARRAY['Yungas', 'Andino', 'Buen Día', 'Aroma'], ARRAY['100g', '250g'], NULL, ARRAY['x25', 'x50']),
    (18, 'Enlatados y Conservas', 36, 'und', 'cj24', 24, FALSE, NULL, NULL, 6, 12, 'Importadora del Pacífico', 'T',
     ARRAY['Atún en Aceite', 'Atún en Agua', 'Sardina en Tomate', 'Durazno en Almíbar', 'Choclo Desgranado',
           'Arveja en Lata', 'Piña en Almíbar', 'Champiñones'],
     ARRAY['Del Mar', 'Campo Verde', 'Sabrosa', 'La Huerta'], ARRAY['170g', '425g'], NULL, NULL),
    (19, 'Salsas y Condimentos', 40, 'und', 'cj12', 12, FALSE, NULL, NULL, 3, 8, 'Importadora del Pacífico', 'T',
     ARRAY['Salsa de Tomate', 'Mayonesa', 'Mostaza', 'Salsa de Soya:ml', 'Salsa Golf', 'Orégano', 'Comino',
           'Pimienta', 'Ají Colorado', 'Sal Yodada'],
     ARRAY['Sabrosa', 'La Huerta', 'Don Pedro', 'Buen Sabor'], ARRAY['100g', '400g'], ARRAY['150ml', '500ml'], NULL),
    (20, 'Cereales', 30, 'und', 'cj12', 12, FALSE, NULL, NULL, 8, 15, 'Comercial Valle Alto', 'T',
     ARRAY['Avena en Hojuelas', 'Hojuelas de Maíz', 'Cereal de Chocolate', 'Granola', 'Quinua Pop',
           'Cereal de Frutas'],
     ARRAY['Andino', 'Buen Día', 'Campo Verde', 'Crocante'], ARRAY['250g', '500g'], NULL, NULL),
    (21, 'Snacks', 36, 'und', 'dsp12', 12, FALSE, NULL, NULL, 1.5, 3, 'Snacks y Dulces Fiesta', 'T',
     ARRAY['Papas Fritas Clásicas', 'Papas Fritas Picantes', 'Chizitos', 'Maní Salado', 'Maní Confitado',
           'Tostitos de Maíz', 'Pipocas'],
     ARRAY['Crocante', 'Buen Sabor', 'Fiesta', 'Snacky'], ARRAY['40g', '150g'], NULL, NULL),
    (22, 'Golosinas', 30, 'und', 'dsp24', 24, FALSE, NULL, NULL, 3, 7, 'Snacks y Dulces Fiesta', 'T',
     ARRAY['Caramelos Surtidos', 'Chicles de Menta', 'Gomitas', 'Chupetines', 'Marshmallows', 'Turrón de Maní'],
     ARRAY['Dulcilandia', 'Fiesta', 'La Abuela', 'Dulce Hogar'], ARRAY['100g', '500g'], NULL, NULL),
    (23, 'Huevos', 16, 'und', NULL, NULL, TRUE, 20, 30, 4, 8, 'Avícola del Valle', 'T',
     ARRAY['Huevo Blanco:u', 'Huevo Rojo:u', 'Huevo de Codorniz:u', 'Huevo Orgánico:u'],
     ARRAY['Avícola del Valle', 'El Corral', 'Granja Feliz'], NULL, NULL, ARRAY['x6', 'x12', 'x30']),
    (24, 'Limpieza del Hogar', 40, 'und', 'cj12', 12, FALSE, NULL, NULL, 5, 14, 'Química Brillo', 'D1',
     ARRAY['Detergente en Polvo', 'Detergente Líquido:ml', 'Lavavajilla:ml', 'Cloro:ml', 'Desinfectante:ml',
           'Limpiavidrios:ml', 'Suavizante:ml', 'Jabón de Lavar'],
     ARRAY['Brillo', 'Limpito', 'Hogar Feliz', 'Espuma'], ARRAY['500g', '1kg'], ARRAY['500ml', '1l'], NULL),
    (25, 'Higiene Personal', 40, 'und', 'cj12', 12, FALSE, NULL, NULL, 5, 14, 'Distribuidora Bella', 'T',
     ARRAY['Jabón de Tocador', 'Shampoo:ml', 'Acondicionador:ml', 'Pasta Dental', 'Desodorante:ml',
           'Cepillo Dental:u', 'Papel Higiénico:u'],
     ARRAY['Suave', 'Fresh', 'Naturalia', 'Bella'], ARRAY['90g', '150g'], ARRAY['200ml', '400ml'], ARRAY['x4', 'x12']),
    (26, 'Papel y Descartables', 30, 'und', 'fd12', 12, FALSE, NULL, NULL, 5, 14, 'Papelera Nacional', 'D2',
     ARRAY['Servilletas:u', 'Papel Toalla:u', 'Vasos Descartables:u', 'Platos Descartables:u', 'Bolsas de Basura:u',
           'Papel Aluminio:u', 'Film Plástico:u'],
     ARRAY['Práctico', 'Hogar Feliz', 'Limpito', 'Espuma'], NULL, NULL, ARRAY['Paquete Chico', 'Paquete Grande']),
    (27, 'Bebés', 30, 'und', 'pq6', 6, FALSE, NULL, NULL, 12, 40, 'Distribuidora Bella', 'D2',
     ARRAY['Pañales Talla P:u', 'Pañales Talla M:u', 'Pañales Talla G:u', 'Toallitas Húmedas:u',
           'Colonia para Bebé:ml', 'Talco para Bebé', 'Papilla de Frutas'],
     ARRAY['Bebito', 'Pequeñín', 'Suave', 'Mimos'], ARRAY['100g', '200g'], ARRAY['100ml', '250ml'], ARRAY['x20', 'x50']),
    (28, 'Mascotas', 26, 'und', NULL, NULL, FALSE, NULL, NULL, 15, 30, 'Agroveterinaria Huellitas', 'D2',
     ARRAY['Alimento para Perro Adulto', 'Alimento para Cachorro', 'Alimento para Gato', 'Snack para Perro',
           'Arena para Gato'],
     ARRAY['Fiel', 'Mascotín', 'Huellitas', 'Campeón'], ARRAY['1kg', '3kg', '8kg'], NULL, NULL),
    (29, 'Repostería', 36, 'und', 'cj24', 24, TRUE, 150, 360, 3, 10, 'Distribuidora Andina', 'T',
     ARRAY['Polvo de Hornear', 'Gelatina de Frutilla', 'Gelatina de Piña', 'Flan de Vainilla', 'Esencia de Vainilla:ml',
           'Leche Condensada', 'Manjar Blanco', 'Coco Rallado', 'Pasas de Uva'],
     ARRAY['Sabrosa', 'Dulce Hogar', 'La Abuela', 'Buen Sabor'], ARRAY['100g', '397g'], ARRAY['30ml', '100ml'], NULL),
    (30, 'Útiles y Bazar', 31, 'und', 'cj12', 12, FALSE, NULL, NULL, 2, 12, 'Papelera Nacional', 'D2',
     ARRAY['Cuaderno 100 Hojas:u', 'Bolígrafo Azul:u', 'Lápiz Negro:u', 'Pilas AA:u', 'Velas Blancas:u', 'Fósforos:u',
           'Foco LED:u', 'Encendedor:u'],
     ARRAY['Escolar', 'Práctico', 'Luz Andina', 'Hogar Feliz'], NULL, NULL, ARRAY['x1', 'x10']);

    INSERT INTO categorias (nombre, created_by, updated_by, created_at, updated_at)
    SELECT nombre, 'admin', 'admin', v_ini, v_ini FROM cat_def ORDER BY orden;

    INSERT INTO depositos (nombre, descripcion, estado, created_by, updated_by, created_at, updated_at) VALUES
        ('Tienda', 'Piso de venta: de aquí descuenta el punto de venta', 'ACTIVO', 'admin', 'admin', v_ini, v_ini),
        ('Depósito 1', 'Almacén de abarrotes, bebidas y limpieza', 'ACTIVO', 'admin', 'admin', v_ini, v_ini),
        ('Depósito 2', 'Almacén de bebés, mascotas, papel y bazar', 'ACTIVO', 'admin', 'admin', v_ini, v_ini);
    SELECT id INTO v_tienda FROM depositos WHERE nombre = 'Tienda';
    SELECT id INTO v_d1 FROM depositos WHERE nombre = 'Depósito 1';
    SELECT id INTO v_d2 FROM depositos WHERE nombre = 'Depósito 2';

    INSERT INTO cajas (nombre, deposito_id, estado, created_by, updated_by, created_at, updated_at)
    VALUES ('Caja 1', v_tienda, 'ACTIVO', 'admin', 'admin', v_ini, v_ini)
    RETURNING id INTO v_caja;

    -- ================================================================== C. proveedores
    -- lt = lead time medio en dias; desv = su variacion; tend = inflacion mensual del costo; alza = subida del ultimo mes
    CREATE TEMP TABLE prov_def (orden int, nombre text, contacto text, telefono text, email text,
                                lt numeric, desv numeric, tend numeric, alza numeric) ON COMMIT DROP;
    INSERT INTO prov_def VALUES
        (1, 'Soalpro', 'Gonzalo Arce Medina', '22451870', 'ventas@soalpro.bo', 4, 0.8, 0.004, 0),
        (2, 'Ferrari', 'Silvia Paredes Rocha', '22783410', 'pedidos@ferrari.bo', 5, 1.0, 0.006, 0.12),
        (3, 'Ceibo', 'Rubén Choque Alanoca', '22830145', 'comercial@ceibo.bo', 6, 2.5, 0.010, 0.08),
        (4, 'Distribuidora Andina', 'Mirtha Salazar Ríos', '22416633', 'ventas@distandina.bo', 3, 0.7, 0.003, 0),
        (5, 'Lácteos del Valle', 'Hernán Torrico Villca', '44251190', 'pedidos@lacteosdelvalle.bo', 1, 0.3, 0.004, 0),
        (6, 'Frigorífico Altiplano', 'Freddy Nina Calle', '22841207', 'ventas@frigoaltiplano.bo', 1, 0.3, 0.008, 0.06),
        (7, 'Agrofresco Rodríguez', 'Elizabeth Rodríguez Copa', '71598420', 'agrofresco@correo.bo', 1, 0.4, 0.010, 0),
        (8, 'Panificadora San Miguel', 'Óscar Ramos Poma', '22790318', 'pedidos@sanmiguel.bo', 1, 0.2, 0.002, 0),
        (9, 'Embotelladora Cascada', 'Verónica Laura Huanca', '22374561', 'ventas@cascada.bo', 3, 0.6, 0.003, 0),
        (10, 'Distribuidora Los Andes', 'Wilson Cruz Chura', '22487702', 'pedidos@losandes.bo', 4, 3.0, 0.005, 0),
        (11, 'Importadora del Pacífico', 'Claudia Ortiz Gómez', '33421876', 'importaciones@pacifico.bo', 7, 3.0, 0.015, 0.10),
        (12, 'Aceites del Oriente', 'Ramiro Medina Pérez', '33569021', 'ventas@aceitesoriente.bo', 4, 0.8, 0.012, 0.07),
        (13, 'Molinera Santa Cruz', 'Lourdes Castro López', '33470958', 'pedidos@molinerasc.bo', 5, 1.0, 0.004, 0),
        (14, 'Comercial Valle Alto', 'Franz Romero Soria', '44723316', 'ventas@vallealto.bo', 4, 1.5, 0.003, 0),
        (15, 'Snacks y Dulces Fiesta', 'Noemí Apaza Ticona', '22265480', 'ventas@fiesta.bo', 3, 0.7, 0.002, 0),
        (16, 'Avícola del Valle', 'Gustavo Flores Mamani', '44318872', 'pedidos@avicoladelvalle.bo', 2, 0.5, 0.006, 0),
        (17, 'Química Brillo', 'Beatriz Gutiérrez Laura', '22558014', 'ventas@quimicabrillo.bo', 5, 1.0, 0.004, 0),
        (18, 'Distribuidora Bella', 'Sergio Vargas Quispe', '22610349', 'pedidos@distbella.bo', 4, 0.8, 0.003, 0),
        (19, 'Papelera Nacional', 'Teresa Mendoza Rivera', '22597713', 'ventas@papeleranacional.bo', 6, 2.0, 0.002, 0),
        (20, 'Agroveterinaria Huellitas', 'Edwin Poma Condori', '71284456', 'huellitas@correo.bo', 5, 1.2, 0.006, 0);
    INSERT INTO proveedores (nombre_empresa, nombre_contacto, telefono, email, activo, created_by, updated_by,
                             created_at, updated_at)
    SELECT nombre, contacto, telefono, email, TRUE, 'admin', 'admin', v_ini, v_ini FROM prov_def ORDER BY orden;
    SELECT id INTO v_ferrari FROM proveedores WHERE nombre_empresa = 'Ferrari';

    -- ================================================================== D. clientes y metodos de pago
    SELECT id INTO t_gen FROM tipos_cliente WHERE nombre = 'GENERAL';
    SELECT id INTO t_frec FROM tipos_cliente WHERE nombre = 'FRECUENTE';
    SELECT id INTO t_may FROM tipos_cliente WHERE nombre = 'MAYORISTA';

    -- 300 personas y 100 negocios. Uno de cada 5 con credito; 1 de cada 50 inactivo.
    INSERT INTO clientes (tipo_cliente_id, documento, nombre, telefono, email, estado, credito_habilitado, limite_credito,
                          created_by, updated_by, created_at, updated_at)
    SELECT CASE WHEN n2 <= 300 THEN CASE WHEN n2 % 5 IN (0, 3) THEN t_frec ELSE t_gen END
                ELSE CASE WHEN n2 % 3 = 0 THEN t_frec ELSE t_may END END,
           CASE WHEN n2 <= 300 THEN (3000000 + n2 * 7919)::text ELSE (1000000000 + n2 * 104729)::text END,
           CASE WHEN n2 <= 300 THEN
                    (ARRAY['María', 'Juan', 'Rosa', 'Carlos', 'Ana', 'Luis', 'Carmen', 'Jorge', 'Patricia', 'Miguel',
                           'Lucía', 'Pedro', 'Elena', 'José', 'Sandra', 'Fernando', 'Gabriela', 'Roberto', 'Silvia',
                           'Marco', 'Daniela', 'Ricardo', 'Verónica', 'Hugo', 'Paola', 'Álvaro', 'Claudia', 'Ramiro',
                           'Mónica', 'Wilson', 'Teresa', 'Edwin', 'Ximena', 'Rodrigo', 'Lourdes', 'Franz', 'Noemí',
                           'Gustavo', 'Beatriz', 'Sergio'])[1 + (n2 * 7) % 40] || ' ' ||
                    (ARRAY['Quispe', 'Mamani', 'Condori', 'Choque', 'Flores', 'Rojas', 'Gutiérrez', 'Vargas', 'Limachi',
                           'Ticona', 'Apaza', 'Callisaya', 'Mendoza', 'Rivera', 'Fernández', 'Aruquipa', 'Huanca',
                           'Laura', 'Poma', 'Torrez', 'Cruz', 'Copa', 'Chura', 'Alanoca', 'Paredes', 'Salazar', 'Ríos',
                           'Medina', 'Torrico', 'Villca', 'Gómez', 'López', 'Pérez', 'Romero', 'Soria', 'Ortiz',
                           'Calle', 'Nina', 'Ramos', 'Castro'])[1 + (n2 * 11) % 40] || ' ' ||
                    (ARRAY['Quispe', 'Mamani', 'Condori', 'Choque', 'Flores', 'Rojas', 'Gutiérrez', 'Vargas', 'Limachi',
                           'Ticona', 'Apaza', 'Callisaya', 'Mendoza', 'Rivera', 'Fernández', 'Aruquipa', 'Huanca',
                           'Laura', 'Poma', 'Torrez', 'Cruz', 'Copa', 'Chura', 'Alanoca', 'Paredes', 'Salazar', 'Ríos',
                           'Medina', 'Torrico', 'Villca', 'Gómez', 'López', 'Pérez', 'Romero', 'Soria', 'Ortiz',
                           'Calle', 'Nina', 'Ramos', 'Castro'])[1 + (n2 * 13 + 5) % 40]
                ELSE (ARRAY['Tienda', 'Restaurante', 'Pensión', 'Snack', 'Panadería', 'Cafetería', 'Minimarket',
                            'Kiosco', 'Pollería', 'Salteñería', 'Hotel', 'Colegio'])[1 + n2 % 12] || ' ' ||
                     (ARRAY['La Esperanza', 'El Sol', 'San Martín', 'Doña Rosa', 'El Buen Gusto', 'Los Andes',
                            'Illimani', 'Santa Cruz', 'El Prado', 'Don Lucho', 'La Familia', 'El Rincón', 'Sopocachi',
                            'Miraflores', 'La Estrella', 'El Puente', 'San Pedro', 'Villa Fátima', 'La Cumbre',
                            'El Alto', 'Buena Vista', 'Las Delicias', 'El Mirador', 'Copacabana', 'San Jorge'])
                         [1 + (n2 * 7) % 25] END,
           CASE WHEN n2 <= 300 THEN '7' || lpad(((n2 * 48271) % 10000000)::text, 7, '0')
                ELSE '2' || lpad(((n2 * 69621) % 10000000)::text, 7, '0') END,
           CASE WHEN n2 % 3 = 0 THEN 'cliente' || n2 || '@correo.bo' END,
           CASE WHEN n2 % 50 = 0 THEN 'INACTIVO' ELSE 'ACTIVO' END,
           n2 % 5 = 0,
           CASE WHEN n2 % 5 <> 0 THEN 0
                WHEN n2 <= 300 THEN 300 + ((n2 * 37) % 8) * 100
                ELSE 1000 + ((n2 * 53) % 11) * 100 END,
           'admin', 'admin', v_ini, v_ini
    FROM generate_series(1, 400) AS n2;

    INSERT INTO metodos_pago (nombre, estado, created_by, updated_by, created_at, updated_at)
    VALUES ('QR', 'ACTIVO', 'admin', 'admin', v_ini, v_ini);
    SELECT id INTO m_efe FROM metodos_pago WHERE nombre = 'EFECTIVO';
    SELECT id INTO m_tar FROM metodos_pago WHERE nombre = 'TARJETA';
    SELECT id INTO m_trf FROM metodos_pago WHERE nombre = 'TRANSFERENCIA';
    SELECT id INTO m_cre FROM metodos_pago WHERE nombre = 'CREDITO';
    SELECT id INTO m_qr FROM metodos_pago WHERE nombre = 'QR';
    IF m_efe IS NULL OR m_tar IS NULL OR m_trf IS NULL OR m_cre IS NULL THEN
        RAISE EXCEPTION 'Faltan metodos de pago de las migraciones (EFECTIVO, TARJETA, TRANSFERENCIA, CREDITO).';
    END IF;
    SELECT array_agg(id ORDER BY id) INTO v_credit_clients FROM clientes WHERE credito_habilitado AND estado = 'ACTIVO';
    SELECT array_agg(id ORDER BY id) INTO v_reg_clients FROM clientes WHERE NOT credito_habilitado AND estado = 'ACTIVO';

    -- ================================================================== E. productos, presentaciones y precios
    CREATE TEMP TABLE prod_def ON COMMIT DROP AS
    SELECT q.* FROM (
        SELECT c.orden, c.nombre AS cat, t.tipo, m.marca, z.tam, z.tam1, c.cuota,
               trim(concat_ws(' ', t.tipo, m.marca, NULLIF(z.tam, ''))) AS nombre,
               row_number() OVER (PARTITION BY c.orden
                                  ORDER BY (trim(concat_ws(' ', t.tipo, m.marca, NULLIF(z.tam, ''))) = 'Panetón Clásico Ferrari 900g') DESC,
                                           md5(concat_ws('|', t.tipo, m.marca, z.tam))) AS rn
        FROM cat_def c
        CROSS JOIN LATERAL (SELECT split_part(x, ':', 1) AS tipo, COALESCE(NULLIF(split_part(x, ':', 2), ''), 'g') AS kind
                            FROM unnest(c.tipos) AS x) t
        CROSS JOIN LATERAL unnest(c.marcas) AS m(marca)
        CROSS JOIN LATERAL (SELECT u.s AS tam, COALESCE(a.arr[1], '') AS tam1
                            FROM (SELECT CASE t.kind WHEN 'ml' THEN c.tam_ml WHEN 'u' THEN c.tam_u ELSE c.tam_g END AS arr) a
                            CROSS JOIN LATERAL unnest(COALESCE(a.arr, ARRAY['']::text[])) AS u(s)) z
    ) q
    WHERE q.rn <= q.cuota;

    ALTER TABLE prod_def ADD COLUMN costo numeric, ADD COLUMN margen numeric, ADD COLUMN vida int;
    UPDATE prod_def pd
    SET costo = round((cd.costo_min + (cd.costo_max - cd.costo_min) * pg_temp.h(pd.nombre || '|costo'))
                      * power(pg_temp.magnitud(pd.tam) / pg_temp.magnitud(pd.tam1), 0.9), 2),
        margen = 1.22 + 0.20 * pg_temp.h(pd.nombre || '|margen') + CASE WHEN cd.perecedero THEN 0.08 ELSE 0 END,
        vida = CASE WHEN cd.perecedero
                    THEN cd.vida_min + floor((cd.vida_max - cd.vida_min + 1) * pg_temp.h(pd.nombre || '|vida'))::int END
    FROM cat_def cd WHERE cd.nombre = pd.cat;

    IF NOT EXISTS (SELECT 1 FROM prod_def WHERE nombre = c_demo) THEN
        RAISE EXCEPTION 'No se genero el producto de la demostracion (%).', c_demo;
    END IF;

    INSERT INTO productos (nombre, descripcion, categoria_id, stock_minimo, es_perecedero, estado, created_by, updated_by,
                           created_at, updated_at)
    SELECT pd.nombre, pd.cat || ' · ' || pd.marca, c.id, 0, cd.perecedero,
           CASE WHEN pd.nombre <> c_demo AND pg_temp.h(pd.nombre || '|inactivo') < 0.01 THEN 'INACTIVO' ELSE 'ACTIVO' END,
           'admin', 'admin', v_ini, v_ini
    FROM prod_def pd JOIN categorias c ON c.nombre = pd.cat JOIN cat_def cd ON cd.nombre = pd.cat
    ORDER BY pd.orden, pd.rn;
    SELECT id INTO v_demo_pid FROM productos WHERE nombre = c_demo;

    -- Presentacion base para todos; la mayor (caja, display...) para ~70 % de los que tienen una en su categoria
    INSERT INTO presentaciones_producto (producto_id, unidad_medida_id, codigo_barras, factor_conversion, es_unidad_base,
                                         created_by, updated_by, created_at, updated_at)
    SELECT p.id, u.id, '7790' || lpad(p.id::text, 7, '0') || '1', 1, TRUE, 'admin', 'admin', v_ini, v_ini
    FROM productos p JOIN prod_def pd ON pd.nombre = p.nombre JOIN cat_def cd ON cd.nombre = pd.cat
    JOIN unidades_medida u ON u.abreviatura = cd.base
    ORDER BY p.id;
    INSERT INTO presentaciones_producto (producto_id, unidad_medida_id, codigo_barras, factor_conversion, es_unidad_base,
                                         created_by, updated_by, created_at, updated_at)
    SELECT p.id, u.id, '7790' || lpad(p.id::text, 7, '0') || '2', cd.alt_factor, FALSE, 'admin', 'admin', v_ini, v_ini
    FROM productos p JOIN prod_def pd ON pd.nombre = p.nombre JOIN cat_def cd ON cd.nombre = pd.cat
    JOIN unidades_medida u ON u.abreviatura = cd.alt
    WHERE cd.alt IS NOT NULL AND (p.id = v_demo_pid OR pg_temp.h(p.nombre || '|alt') < 0.7)
    ORDER BY p.id;

    -- Precio general de la presentacion base (redondeado a 10 centavos hacia arriba)
    INSERT INTO precios_presentacion (presentacion_id, tipo_cliente_id, cantidad_minima, precio, estado,
                                      created_by, updated_by, created_at, updated_at)
    SELECT pp.id, NULL, 1, ceil(pd.costo * pd.margen * 10) / 10.0, 'ACTIVO', 'admin', 'admin', v_ini, v_ini
    FROM presentaciones_producto pp JOIN productos p ON p.id = pp.producto_id JOIN prod_def pd ON pd.nombre = p.nombre
    WHERE pp.es_unidad_base;
    -- Presentacion mayor: 8 % menos por unidad
    INSERT INTO precios_presentacion (presentacion_id, tipo_cliente_id, cantidad_minima, precio, estado,
                                      created_by, updated_by, created_at, updated_at)
    SELECT pp.id, NULL, 1, ceil(pd.costo * pd.margen * pp.factor_conversion * 0.92 * 10) / 10.0, 'ACTIVO',
           'admin', 'admin', v_ini, v_ini
    FROM presentaciones_producto pp JOIN productos p ON p.id = pp.producto_id JOIN prod_def pd ON pd.nombre = p.nombre
    WHERE NOT pp.es_unidad_base;
    -- Descuento por volumen para todos (6 o mas unidades) en ~15 % de los productos
    INSERT INTO precios_presentacion (presentacion_id, tipo_cliente_id, cantidad_minima, precio, estado,
                                      created_by, updated_by, created_at, updated_at)
    SELECT pp.id, NULL, 6, ceil(pd.costo * pd.margen * 0.95 * 10) / 10.0, 'ACTIVO', 'admin', 'admin', v_ini, v_ini
    FROM presentaciones_producto pp JOIN productos p ON p.id = pp.producto_id JOIN prod_def pd ON pd.nombre = p.nombre
    WHERE pp.es_unidad_base AND pg_temp.h(p.nombre || '|vol') < 0.15;
    -- Cliente frecuente: 3 % menos en ~40 % de los productos
    INSERT INTO precios_presentacion (presentacion_id, tipo_cliente_id, cantidad_minima, precio, estado,
                                      created_by, updated_by, created_at, updated_at)
    SELECT pp.id, t_frec, 1, ceil(pd.costo * pd.margen * 0.97 * 10) / 10.0, 'ACTIVO', 'admin', 'admin', v_ini, v_ini
    FROM presentaciones_producto pp JOIN productos p ON p.id = pp.producto_id JOIN prod_def pd ON pd.nombre = p.nombre
    WHERE pp.es_unidad_base AND pg_temp.h(p.nombre || '|frec') < 0.40;
    -- Mayorista: 10 % menos desde 12 unidades, y 5 % menos en la presentacion mayor, en ~50 % de los productos
    INSERT INTO precios_presentacion (presentacion_id, tipo_cliente_id, cantidad_minima, precio, estado,
                                      created_by, updated_by, created_at, updated_at)
    SELECT pp.id, t_may, CASE WHEN pp.es_unidad_base THEN 12 ELSE 1 END,
           CASE WHEN pp.es_unidad_base THEN ceil(pd.costo * pd.margen * 0.90 * 10) / 10.0
                ELSE ceil(pd.costo * pd.margen * pp.factor_conversion * 0.92 * 0.95 * 10) / 10.0 END,
           'ACTIVO', 'admin', 'admin', v_ini, v_ini
    FROM presentaciones_producto pp JOIN productos p ON p.id = pp.producto_id JOIN prod_def pd ON pd.nombre = p.nombre
    WHERE pg_temp.h(p.nombre || '|may') < 0.50;

    -- ================================================================== F. perfiles de simulacion por producto
    --   A alta rotacion | B media | C baja | D demanda volatil | E dejaron de venderse hace mas de 90 dias (SIN_DEMANDA)
    --   F producto nuevo, menos de 90 dias de historia (DATOS_INSUFICIENTES) | G nunca pedido a un proveedor (SIN_PROVEEDOR)
    CREATE TEMP TABLE ps (
        pid bigint PRIMARY KEY, cat text, marca text, rango int, perfil char(1), peso numeric,
        prov bigint, lt_media numeric, lt_desv numeric, costo0 numeric, tendencia numeric, alza numeric,
        vida int, perecedero boolean, pres_base bigint, pres_alt bigint, factor_alt numeric, dep_rec bigint,
        dem_esp numeric, lanzamiento int, ordenable boolean, min_dias numeric, ped_dias numeric,
        vendido boolean NOT NULL DEFAULT FALSE
    ) ON COMMIT DROP;

    INSERT INTO ps (pid, cat, marca, rango, perecedero, vida, costo0, prov, dep_rec)
    SELECT p.id, pd.cat, pd.marca, row_number() OVER (ORDER BY md5(p.nombre)), cd.perecedero, pd.vida, pd.costo,
           (SELECT pv.id FROM proveedores pv WHERE pv.nombre_empresa = CASE
                WHEN pd.cat = 'Panetones' THEN CASE WHEN pd.marca = 'Soalpro' THEN 'Soalpro' ELSE 'Ferrari' END
                WHEN pd.cat = 'Chocolates' THEN CASE WHEN pd.marca = 'Ferrari' THEN 'Ferrari' ELSE 'Ceibo' END
                WHEN pd.cat = 'Galletas' THEN CASE WHEN pd.marca = 'Ferrari' THEN 'Ferrari' ELSE 'Soalpro' END
                ELSE cd.prov END),
           CASE cd.dep WHEN 'D1' THEN v_d1 WHEN 'D2' THEN v_d2 ELSE v_tienda END
    FROM productos p JOIN prod_def pd ON pd.nombre = p.nombre JOIN cat_def cd ON cd.nombre = pd.cat
    WHERE p.estado = 'ACTIVO';

    UPDATE ps SET pres_base = pp.id FROM presentaciones_producto pp WHERE pp.producto_id = ps.pid AND pp.es_unidad_base;
    UPDATE ps SET pres_alt = pp.id, factor_alt = pp.factor_conversion
    FROM presentaciones_producto pp WHERE pp.producto_id = ps.pid AND NOT pp.es_unidad_base;
    UPDATE ps SET lt_media = pv.lt, lt_desv = pv.desv, tendencia = pv.tend, alza = pv.alza
    FROM proveedores p2 JOIN prov_def pv ON pv.nombre = p2.nombre_empresa WHERE p2.id = ps.prov;

    SELECT count(*) INTO n FROM ps;
    UPDATE ps SET perfil = CASE
        WHEN rango <= 0.12 * n THEN 'A' WHEN rango <= 0.42 * n THEN 'B' WHEN rango <= 0.74 * n THEN 'C'
        WHEN rango <= 0.86 * n THEN 'D' WHEN rango <= 0.91 * n THEN 'E' WHEN rango <= 0.96 * n THEN 'F' ELSE 'G' END;
    -- Los frescos rotan siempre; los de temporada tambien (y se piden)
    UPDATE ps SET perfil = CASE WHEN rango % 3 = 0 THEN 'A' ELSE 'B' END
    WHERE cat IN ('Carnes', 'Frutas', 'Verduras', 'Panadería', 'Lácteos', 'Huevos');
    UPDATE ps SET perfil = CASE WHEN perfil IN ('A', 'D') THEN perfil ELSE 'B' END
    WHERE cat IN ('Panetones', 'Chocolates', 'Galletas');
    UPDATE ps SET perfil = 'A' WHERE pid = v_demo_pid;

    UPDATE ps SET
        peso = CASE perfil WHEN 'A' THEN 10 WHEN 'B' THEN 4 WHEN 'C' THEN 1.5 WHEN 'D' THEN 3 WHEN 'E' THEN 2
                           WHEN 'F' THEN 3 ELSE 1.5 END,
        lanzamiento = CASE WHEN perfil = 'F' THEN p_dias - 40 ELSE 0 END,
        ordenable = perfil NOT IN ('E', 'G'),
        min_dias = 3 + (rango % 4) + ceil(lt_media),
        ped_dias = 16 + (rango % 9);
    -- Perecederos: se pide para menos dias y se repone antes de que venza
    UPDATE ps SET ped_dias = LEAST(ped_dias, GREATEST(2, floor(vida * 0.45))),
                  min_dias = LEAST(min_dias, GREATEST(2, floor(vida * 0.35)) + ceil(lt_media))
    WHERE perecedero;
    -- Demanda esperada por dia ("lo que el encargado cree"): reparte las unidades totales segun el peso
    UPDATE ps SET dem_esp = round(peso / NULLIF((SELECT sum(peso) FROM ps), 0)
                                  * (p_ventas * 2.0 * 2.8 / (p_dias + 1)), 4);

    UPDATE productos p SET stock_minimo = CASE WHEN ps.perfil IN ('E', 'G') THEN 5 ELSE GREATEST(ceil(ps.dem_esp * 4), 2) END
    FROM ps WHERE ps.pid = p.id;
    -- Los productos nuevos se dieron de alta poco antes de empezar a venderse
    UPDATE productos p SET created_at = (current_date - p_dias) + (ps.lanzamiento - 14) + time '10:00',
                           updated_at = (current_date - p_dias) + (ps.lanzamiento - 14) + time '10:00'
    FROM ps WHERE ps.pid = p.id AND ps.perfil = 'F';

    -- Parametros de reorden: los G no tienen proveedor asignado ni compras (SIN_PROVEEDOR)
    INSERT INTO parametros_reorden (producto_id, costo_pedido, costo_almacen_pct, nivel_servicio, proveedor_id, activo,
                                    updated_by, updated_at)
    SELECT ps.pid, 30 + round(50 * pg_temp.h(ps.pid || '|cp')),
           round(0.20 + 0.10 * pg_temp.h(ps.pid || '|ca'), 2),
           CASE WHEN ps.perfil = 'A' THEN 0.98 WHEN ps.perecedero THEN 0.90 ELSE 0.95 END,
           CASE WHEN ps.perfil = 'G' THEN NULL ELSE ps.prov END, TRUE, 'compras01', v_ini
    FROM ps ORDER BY ps.pid;

    -- ================================================================== G. tablas de trabajo y ventas por dia
    CREATE TEMP TABLE pend (pedido bigint, det bigint, pid bigint, qty numeric, costo numeric, llegada date,
                            dep bigint, vida int, perecedero boolean) ON COMMIT DROP;
    CREATE TEMP TABLE wd (pid bigint, cum numeric) ON COMMIT DROP;
    CREATE INDEX ON wd (cum);
    CREATE TEMP TABLE pos (pid bigint PRIMARY KEY, stock numeric, transito numeric) ON COMMIT DROP;
    CREATE TEMP TABLE pedir (pid bigint, prov bigint, dep bigint, qty numeric, costo numeric) ON COMMIT DROP;
    CREATE TEMP TABLE dias (dk int PRIMARY KEY, w numeric, nv int) ON COMMIT DROP;

    v_frac := GREATEST(0, LEAST(1, (extract(epoch FROM v_lim - date_trunc('day', v_lim)) / 3600.0 - 8.5) / 11.5));
    INSERT INTO dias (dk, w)
    SELECT g, (CASE extract(dow FROM current_date - g) WHEN 0 THEN 0.6 WHEN 6 THEN 1.3 ELSE 1.0 END)
              * (CASE extract(month FROM current_date - g) WHEN 12 THEN 1.25 WHEN 11 THEN 1.1 ELSE 1.0 END)
              * (0.85 + 0.3 * random()) * CASE WHEN g = 0 THEN v_frac ELSE 1 END
    FROM generate_series(0, p_dias) g;
    SELECT sum(w) INTO v_total_w FROM dias;
    UPDATE dias SET nv = round(p_ventas * w / v_total_w);

    -- ================================================================== H. inventario inicial (hace p_dias + 1 dias)
    -- Lo que se recibe en un deposito arranca repartido: algo en la Tienda y el resto en su deposito
    d := current_date - (p_dias + 1);
    FOR r IN SELECT * FROM ps WHERE perfil <> 'F' ORDER BY pid LOOP
        INSERT INTO lotes (producto_id, numero_lote, fecha_vencimiento, costo_unitario_compra, porcentaje_descuento_vencimiento,
                           created_by, updated_by, created_at, updated_at)
        VALUES (r.pid, 'INI-' || lpad(r.pid::text, 5, '0'),
                CASE WHEN r.perecedero THEN d + r.vida + ((r.rango * 5) % GREATEST(2, r.vida / 3)) END,
                round(r.costo0, 4), 0, 'admin', 'admin', d + time '07:00', d + time '07:00')
        RETURNING id INTO v_lote;
        v_cant := CASE r.perfil WHEN 'E' THEN 40
                                WHEN 'G' THEN GREATEST(ceil(r.dem_esp * 120), 30)
                                ELSE GREATEST(ceil(r.dem_esp * LEAST(22, COALESCE(r.vida * 0.7, 22))), 12) END;
        IF r.dep_rec = v_tienda OR r.perfil IN ('E', 'G') THEN
            PERFORM pg_temp.stock(v_tienda, v_lote, v_cant, d + time '07:00');
        ELSE
            PERFORM pg_temp.stock(v_tienda, v_lote, GREATEST(ceil(v_cant * 0.4), 6), d + time '07:00');
            PERFORM pg_temp.stock(r.dep_rec, v_lote, ceil(v_cant * 0.9), d + time '07:00');
        END IF;
    END LOOP;
    FOR r IN SELECT id FROM depositos ORDER BY id LOOP
        INSERT INTO movimientos_inventarios (tipo_movimiento, deposito_destino_id, usuario_id, fecha_movimiento, observacion,
                                             referencia_tipo)
        VALUES ('ENTRADA', r.id, v_admin, d + time '07:00', 'Inventario inicial', 'INVENTARIO_INICIAL')
        RETURNING id INTO v_mov;
        INSERT INTO movimiento_inventario_detalle (movimiento_id, producto_id, lote_id, cantidad)
        SELECT v_mov, l2.producto_id, l2.id, i2.stock_actual
        FROM inventarios i2 JOIN lotes l2 ON l2.id = i2.lote_id WHERE i2.deposito_id = r.id ORDER BY l2.id;
    END LOOP;

    -- ================================================================== I. simulacion dia por dia
    FOR k IN REVERSE p_dias..0 LOOP
        d := current_date - k;
        v_idx := p_dias - k;                            -- 0 = primer dia

        -- I1. descuento por vencimiento proximo y baja semanal (lunes) de lotes vencidos
        UPDATE lotes l2 SET porcentaje_descuento_vencimiento = 20, updated_at = d + time '06:00'
        FROM ps
        WHERE ps.pid = l2.producto_id AND l2.fecha_vencimiento IS NOT NULL
          AND l2.fecha_vencimiento - d BETWEEN 0 AND GREATEST(1, LEAST(6, ps.vida / 5))
          AND l2.porcentaje_descuento_vencimiento = 0 AND l2.deleted_at IS NULL;

        IF extract(dow FROM d) = 1 THEN
            FOR r IN SELECT i.deposito_id, i.lote_id, i.stock_actual, l2.producto_id
                     FROM inventarios i JOIN lotes l2 ON l2.id = i.lote_id
                     WHERE l2.fecha_vencimiento < d AND i.stock_actual > 0 ORDER BY i.deposito_id, i.lote_id LOOP
                INSERT INTO movimientos_inventarios (tipo_movimiento, deposito_origen_id, usuario_id, fecha_movimiento, observacion)
                VALUES ('AJUSTE_NEGATIVO', r.deposito_id, v_repos[1 + (k % 2)], d + time '07:30', 'Baja por vencimiento')
                RETURNING id INTO v_mov;
                INSERT INTO movimiento_inventario_detalle (movimiento_id, producto_id, lote_id, cantidad)
                VALUES (v_mov, r.producto_id, r.lote_id, r.stock_actual);
                PERFORM pg_temp.stock(r.deposito_id, r.lote_id, -r.stock_actual, d + time '07:30');
                n_mermas := n_mermas + 1;
            END LOOP;
        END IF;

        -- I2. llegadas de pedidos (crean un lote por producto, con su costo y vencimiento)
        FOR r IN SELECT DISTINCT pedido, dep FROM pend WHERE llegada = d ORDER BY pedido LOOP
            t := LEAST(d + time '09:30' + random() * interval '90 minutes', v_lim);
            v_user := v_repos[1 + (r.pedido % 2)];
            SELECT username INTO v_username FROM usuarios WHERE id = v_user;
            INSERT INTO recepciones_pedido (pedido_id, usuario_id, fecha_recepcion, numero_guia, observacion)
            VALUES (r.pedido, v_user, t, 'GR-' || lpad(r.pedido::text, 6, '0'), 'Entrega completa')
            RETURNING id INTO v_rec;
            INSERT INTO movimientos_inventarios (tipo_movimiento, deposito_destino_id, usuario_id, fecha_movimiento, observacion,
                                                 referencia_tipo, referencia_id)
            VALUES ('ENTRADA', r.dep, v_user, t, 'Recepción del pedido', 'PEDIDO_PROVEEDOR', r.pedido)
            RETURNING id INTO v_mov;
            FOR lt IN SELECT * FROM pend WHERE pedido = r.pedido ORDER BY det LOOP
                INSERT INTO lotes (producto_id, numero_lote, fecha_vencimiento, costo_unitario_compra,
                                   porcentaje_descuento_vencimiento, created_by, updated_by, created_at, updated_at)
                VALUES (lt.pid, 'L' || to_char(d, 'YYMMDD') || '-' || lpad(r.pedido::text, 5, '0') || '-' || lpad(lt.pid::text, 5, '0'),
                        CASE WHEN lt.perecedero THEN d + lt.vida END, lt.costo, 0, v_username, v_username, t, t)
                RETURNING id INTO v_lote;
                INSERT INTO recepcion_pedido_detalle (recepcion_id, pedido_detalle_id, lote_id, cantidad)
                VALUES (v_rec, lt.det, v_lote, lt.qty);
                UPDATE pedido_proveedor_detalle SET cantidad_recibida = lt.qty WHERE id = lt.det;
                PERFORM pg_temp.stock(r.dep, v_lote, lt.qty, t);
                INSERT INTO movimiento_inventario_detalle (movimiento_id, producto_id, lote_id, cantidad)
                VALUES (v_mov, lt.pid, v_lote, lt.qty);
            END LOOP;
            UPDATE pedidos_proveedor SET estado = 'RECIBIDO', updated_at = t, updated_by = v_username WHERE id = r.pedido;
            DELETE FROM pend WHERE pedido = r.pedido;
        END LOOP;

        -- I3. traslados de los depositos a la Tienda cuando el piso de venta se queda corto (FEFO)
        t := LEAST(d + time '07:45', v_lim);
        v_tr1 := NULL; v_tr2 := NULL;
        FOR r IN SELECT ps.pid, ps.dep_rec, ceil(ps.dem_esp * pg_temp.temporada(ps.cat, d) * 7) AS q
                 FROM ps
                 WHERE ps.dep_rec <> v_tienda AND ps.dem_esp > 0
                   AND COALESCE((SELECT sum(i.stock_actual) FROM inventarios i JOIN lotes l2 ON l2.id = i.lote_id
                                 WHERE i.deposito_id = v_tienda AND l2.producto_id = ps.pid
                                   AND (l2.fecha_vencimiento IS NULL OR l2.fecha_vencimiento >= d)), 0)
                       < ps.dem_esp * pg_temp.temporada(ps.cat, d) * 3
                 ORDER BY ps.dep_rec, ps.pid LOOP
            v_rem := r.q;
            FOR lt IN SELECT i.lote_id, i.stock_actual
                      FROM inventarios i JOIN lotes l2 ON l2.id = i.lote_id
                      WHERE i.deposito_id = r.dep_rec AND l2.producto_id = r.pid AND i.stock_actual > 0
                        AND (l2.fecha_vencimiento IS NULL OR l2.fecha_vencimiento >= d)
                      ORDER BY l2.fecha_vencimiento NULLS LAST, l2.id LOOP
                EXIT WHEN v_rem <= 0;
                v_take := LEAST(v_rem, lt.stock_actual);
                IF r.dep_rec = v_d1 AND v_tr1 IS NULL THEN
                    INSERT INTO movimientos_inventarios (tipo_movimiento, deposito_origen_id, deposito_destino_id, usuario_id,
                                                         fecha_movimiento, observacion)
                    VALUES ('TRASLADO', v_d1, v_tienda, v_repos[1 + (k % 2)], t, 'Reposición del piso de venta')
                    RETURNING id INTO v_tr1;
                    n_traslados := n_traslados + 1;
                ELSIF r.dep_rec = v_d2 AND v_tr2 IS NULL THEN
                    INSERT INTO movimientos_inventarios (tipo_movimiento, deposito_origen_id, deposito_destino_id, usuario_id,
                                                         fecha_movimiento, observacion)
                    VALUES ('TRASLADO', v_d2, v_tienda, v_repos[1 + ((k + 1) % 2)], t, 'Reposición del piso de venta')
                    RETURNING id INTO v_tr2;
                    n_traslados := n_traslados + 1;
                END IF;
                INSERT INTO movimiento_inventario_detalle (movimiento_id, producto_id, lote_id, cantidad)
                VALUES (CASE WHEN r.dep_rec = v_d1 THEN v_tr1 ELSE v_tr2 END, r.pid, lt.lote_id, v_take);
                PERFORM pg_temp.stock(r.dep_rec, lt.lote_id, -v_take, t);
                PERFORM pg_temp.stock(v_tienda, lt.lote_id, v_take, t);
                v_rem := v_rem - v_take;
            END LOOP;
        END LOOP;

        -- I4. turno del dia (los domingos atiende la supervisora; el resto alternan los cajeros)
        v_turno := NULL;
        IF k > 0 OR v_lim > d + time '08:45' THEN
            v_user := CASE WHEN extract(dow FROM d) = 0 THEN v_supervisor ELSE v_cajeros[1 + (v_idx % 2)] END;
            INSERT INTO turnos_caja (caja_id, usuario_id, fecha_apertura, monto_apertura, estado)
            VALUES (v_caja, v_user, d + time '08:00', 200, 'ABIERTO')
            RETURNING id INTO v_turno;
        END IF;

        -- I5. pesos de venta del dia (temporada, volatiles, nuevos y discontinuados)
        DELETE FROM wd;
        INSERT INTO wd (pid, cum)
        SELECT pid, sum(w) OVER (ORDER BY pid)
        FROM (SELECT pid,
                     peso * pg_temp.temporada(cat, d)
                          * CASE WHEN perfil = 'D' THEN exp(1.0 * pg_temp.randn()) ELSE 1 END
                          * CASE WHEN perfil = 'F' AND v_idx < lanzamiento THEN 0 ELSE 1 END
                          * CASE WHEN perfil = 'E' AND v_idx >= 8 THEN 0 ELSE 1 END
                          -- los primeros dias se mueve todo el catalogo: asi cada producto tiene 90 dias de historial
                          * CASE WHEN v_idx < 10 AND NOT vendido THEN 8 ELSE 1 END AS w
              FROM ps) q
        WHERE w > 0;
        SELECT max(cum) INTO v_maxcum FROM wd;

        -- I6. ventas
        v_n_dia := CASE WHEN v_turno IS NULL THEN 0 ELSE (SELECT nv FROM dias WHERE dias.dk = k) END;
        t_ini := d + time '08:30';
        t_fin := CASE WHEN k = 0 THEN LEAST(d + time '20:00', v_lim) ELSE d + time '20:00' END;
        IF t_fin <= t_ini THEN v_n_dia := 0; END IF;
        SELECT usuario_id INTO v_user FROM turnos_caja WHERE id = v_turno;
        SELECT username INTO v_username FROM usuarios WHERE id = v_user;

        -- si una venta se queda sin lineas (todo sin stock) se descarta y se intenta otra
        s := 0; v_att := 0;
        WHILE s < COALESCE(v_n_dia, 0) AND v_att < COALESCE(v_n_dia, 0) * 2 LOOP
            s := s + 1; v_att := v_att + 1;
            t := t_ini + (t_fin - t_ini) * ((s - random()) / v_n_dia);

            v_u := random();
            v_credito := FALSE; v_cliente := NULL; v_tipo := NULL;
            IF v_u < p_prob_credito THEN
                v_cliente := v_credit_clients[1 + floor(random() * array_length(v_credit_clients, 1))::int];
                v_credito := TRUE;
            ELSIF v_u < p_prob_credito + p_prob_cliente THEN
                v_cliente := v_reg_clients[1 + floor(random() * array_length(v_reg_clients, 1))::int];
            END IF;
            IF v_cliente IS NOT NULL THEN
                SELECT tipo_cliente_id INTO v_tipo FROM clientes WHERE id = v_cliente;
            END IF;

            INSERT INTO ventas (numero_venta, turno_id, usuario_id, cliente_id, tipo_cliente_id, deposito_id, estado, fecha_venta)
            VALUES ('V-' || lpad(nextval('seq_numero_venta')::text, 8, '0'), v_turno, v_user, v_cliente, v_tipo, v_tienda,
                    'COMPLETADA', t)
            RETURNING id, numero_venta INTO v_venta, v_numero;

            v_x := random();
            v_n_lineas := CASE WHEN v_x < 0.40 THEN 1 WHEN v_x < 0.70 THEN 2 WHEN v_x < 0.90 THEN 3 ELSE 4 END;
            v_sub := 0; v_desc := 0; v_usados := ARRAY[]::bigint[];
            v_first_det := NULL;

            FOR l IN 1..v_n_lineas LOOP
                v_pid := NULL; v_intentos := 0;
                WHILE v_pid IS NULL AND v_intentos < 3 LOOP
                    v_intentos := v_intentos + 1;
                    v_x := random() * v_maxcum;
                    SELECT pid INTO v_pid FROM wd WHERE cum >= v_x ORDER BY cum LIMIT 1;
                    IF v_pid = ANY (v_usados) THEN v_pid := NULL; END IF;
                END LOOP;
                CONTINUE WHEN v_pid IS NULL;
                v_usados := v_usados || v_pid;
                SELECT pres_base, pres_alt, factor_alt INTO pr FROM ps WHERE ps.pid = v_pid;

                -- cantidad: casi siempre unidades sueltas; a veces la presentacion mayor
                v_qty := LEAST(1 + floor(-ln(1 - random()) * 1.2), 8);
                v_pres := pr.pres_base; v_factor := 1;
                IF pr.pres_alt IS NOT NULL AND random() < 0.08 THEN
                    v_pres := pr.pres_alt; v_factor := pr.factor_alt; v_qty := 1;
                END IF;
                v_need := v_qty * v_factor;

                SELECT COALESCE(sum(i.stock_actual), 0) INTO v_avail
                FROM inventarios i JOIN lotes l2 ON l2.id = i.lote_id
                WHERE i.deposito_id = v_tienda AND l2.producto_id = v_pid AND i.stock_actual > 0
                  AND (l2.fecha_vencimiento IS NULL OR l2.fecha_vencimiento >= d);
                IF v_avail < 1 THEN
                    n_quiebres := n_quiebres + 1;
                    CONTINUE;
                END IF;
                IF v_factor > 1 THEN
                    -- el formato mayor solo se vende si el primer lote FEFO lo cubre entero; si no, se vende suelto
                    IF COALESCE((SELECT i.stock_actual FROM inventarios i JOIN lotes l2 ON l2.id = i.lote_id
                                 WHERE i.deposito_id = v_tienda AND l2.producto_id = v_pid AND i.stock_actual > 0
                                   AND (l2.fecha_vencimiento IS NULL OR l2.fecha_vencimiento >= d)
                                 ORDER BY l2.fecha_vencimiento NULLS LAST, l2.id LIMIT 1), 0) < v_need THEN
                        v_pres := pr.pres_base; v_factor := 1; v_qty := LEAST(v_need, 8); v_need := v_qty;
                    END IF;
                END IF;
                IF v_avail < v_need THEN
                    v_qty := floor(v_avail / v_factor); v_need := v_qty * v_factor;
                    IF v_qty < 1 THEN n_quiebres := n_quiebres + 1; CONTINUE; END IF;
                END IF;

                SELECT precio INTO v_price FROM precios_presentacion
                WHERE presentacion_id = v_pres AND deleted_at IS NULL AND estado = 'ACTIVO'
                  AND (tipo_cliente_id = v_tipo OR tipo_cliente_id IS NULL) AND cantidad_minima <= v_qty
                ORDER BY (tipo_cliente_id IS NOT NULL) DESC, cantidad_minima DESC LIMIT 1;
                IF v_price IS NULL THEN CONTINUE; END IF;

                -- FEFO en cascada: un renglon por lote, con el costo del lote
                v_rem := v_need;
                FOR lt IN SELECT i.lote_id, i.stock_actual, l2.porcentaje_descuento_vencimiento AS pct,
                                 l2.costo_unitario_compra AS costo
                          FROM inventarios i JOIN lotes l2 ON l2.id = i.lote_id
                          WHERE i.deposito_id = v_tienda AND l2.producto_id = v_pid AND i.stock_actual > 0
                            AND (l2.fecha_vencimiento IS NULL OR l2.fecha_vencimiento >= d)
                          ORDER BY l2.fecha_vencimiento NULLS LAST, l2.id LOOP
                    EXIT WHEN v_rem <= 0;
                    v_take := LEAST(v_rem, lt.stock_actual);
                    v_line_desc := round(v_price * (v_take / v_factor) * lt.pct / 100, 2);
                    INSERT INTO venta_detalle (venta_id, producto_id, presentacion_id, cantidad, factor_conversion,
                                               precio_unitario, descuento, subtotal)
                    VALUES (v_venta, v_pid, v_pres, v_take / v_factor, v_factor, v_price, v_line_desc,
                            round(v_price * (v_take / v_factor), 2) - v_line_desc)
                    RETURNING id INTO v_vdet;
                    INSERT INTO venta_detalle_lote (venta_detalle_id, lote_id, cantidad, costo_unitario)
                    VALUES (v_vdet, lt.lote_id, v_take, lt.costo);
                    PERFORM pg_temp.stock(v_tienda, lt.lote_id, -v_take, t);
                    v_sub := v_sub + round(v_price * (v_take / v_factor), 2);
                    v_desc := v_desc + v_line_desc;
                    v_rem := v_rem - v_take;
                    IF v_first_det IS NULL THEN
                        v_first_det := v_vdet; v_first_lote := lt.lote_id; v_first_factor := v_factor;
                        v_first_qty := v_take / v_factor; v_first_sub := round(v_price * (v_take / v_factor), 2) - v_line_desc;
                    END IF;
                END LOOP;
            END LOOP;

            IF v_first_det IS NULL THEN
                DELETE FROM ventas WHERE id = v_venta;
                s := s - 1;
                CONTINUE;
            END IF;

            v_total := v_sub - v_desc; v_vuelto := 0;

            -- credito: respeta el limite del cliente; si no alcanza, se cobra al contado
            IF v_credito THEN
                SELECT limite_credito INTO v_limite FROM clientes WHERE id = v_cliente;
                SELECT COALESCE(sum(saldo), 0) INTO v_saldo FROM cuentas_por_cobrar WHERE cliente_id = v_cliente AND estado = 'PENDIENTE';
                v_cred := CASE WHEN random() < 0.5 THEN v_total ELSE round(v_total / 2, 2) END;
                IF v_saldo + v_cred > COALESCE(v_limite, 0) OR v_cred <= 0 THEN v_credito := FALSE; END IF;
            END IF;

            IF v_credito THEN
                INSERT INTO venta_pagos (venta_id, metodo_pago_id, monto) VALUES (v_venta, m_cre, v_cred);
                IF v_cred < v_total THEN
                    INSERT INTO venta_pagos (venta_id, metodo_pago_id, monto) VALUES (v_venta, m_efe, v_total - v_cred);
                END IF;
                INSERT INTO cuentas_por_cobrar (cliente_id, venta_id, monto_original, saldo, estado, fecha, created_by, updated_by,
                                                created_at, updated_at)
                VALUES (v_cliente, v_venta, v_cred, v_cred, 'PENDIENTE', t, v_username, v_username, t, t);
                n_cred := n_cred + 1;
            ELSE
                v_x := random();
                IF v_x < 0.50 THEN
                    v_recibido := ceil(v_total / CASE WHEN v_total > 50 THEN 10 ELSE 5 END) * CASE WHEN v_total > 50 THEN 10 ELSE 5 END;
                    v_vuelto := v_recibido - v_total;
                    INSERT INTO venta_pagos (venta_id, metodo_pago_id, monto) VALUES (v_venta, m_efe, v_total);
                ELSIF v_x < 0.65 THEN
                    INSERT INTO venta_pagos (venta_id, metodo_pago_id, monto, referencia)
                    VALUES (v_venta, m_tar, v_total, 'AUT-' || lpad((floor(random() * 1000000))::text, 6, '0'));
                ELSIF v_x < 0.85 THEN
                    INSERT INTO venta_pagos (venta_id, metodo_pago_id, monto, referencia)
                    VALUES (v_venta, m_qr, v_total, 'QR-' || lpad((floor(random() * 100000000))::text, 8, '0'));
                ELSIF v_x < 0.91 THEN
                    INSERT INTO venta_pagos (venta_id, metodo_pago_id, monto, referencia)
                    VALUES (v_venta, m_trf, v_total, 'TRF-' || lpad((floor(random() * 10000000))::text, 7, '0'));
                ELSE
                    INSERT INTO venta_pagos (venta_id, metodo_pago_id, monto) VALUES (v_venta, m_efe, round(v_total / 2, 2));
                    INSERT INTO venta_pagos (venta_id, metodo_pago_id, monto, referencia)
                    VALUES (v_venta, m_qr, v_total - round(v_total / 2, 2),
                            'QR-' || lpad((floor(random() * 100000000))::text, 8, '0'));
                END IF;
            END IF;

            -- kardex de la venta
            INSERT INTO movimientos_inventarios (tipo_movimiento, deposito_origen_id, usuario_id, fecha_movimiento, observacion,
                                                 referencia_tipo, referencia_id)
            VALUES ('SALIDA', v_tienda, v_user, t, 'Venta ' || v_numero, 'VENTA', v_venta)
            RETURNING id INTO v_mov;
            INSERT INTO movimiento_inventario_detalle (movimiento_id, producto_id, lote_id, cantidad)
            SELECT v_mov, vd.producto_id, vdl.lote_id, vdl.cantidad
            FROM venta_detalle vd JOIN venta_detalle_lote vdl ON vdl.venta_detalle_id = vd.id WHERE vd.venta_id = v_venta;

            v_anulada := NOT v_credito AND random() < p_prob_anulada AND t + interval '8 minutes' <= t_fin;
            UPDATE ventas SET subtotal = v_sub, descuento_total = v_desc, total = v_total, vuelto = v_vuelto,
                   estado = CASE WHEN v_anulada THEN 'ANULADA' ELSE 'COMPLETADA' END,
                   anulada_por = CASE WHEN v_anulada THEN v_username END,
                   fecha_anulacion = CASE WHEN v_anulada THEN t + interval '8 minutes' END,
                   motivo_anulacion = CASE WHEN v_anulada THEN 'El cliente cambió de opinión antes de retirarse' END
            WHERE id = v_venta;
            n_ventas := n_ventas + 1;

            IF v_anulada THEN
                -- la anulacion devuelve el stock a sus lotes
                n_anul := n_anul + 1;
                INSERT INTO movimientos_inventarios (tipo_movimiento, deposito_destino_id, usuario_id, fecha_movimiento, observacion,
                                                     referencia_tipo, referencia_id)
                VALUES ('ENTRADA', v_tienda, v_user, t + interval '8 minutes', 'Anulación de la venta ' || v_numero,
                        'ANULACION_VENTA', v_venta)
                RETURNING id INTO v_mov;
                FOR ln IN SELECT vd.producto_id, vdl.lote_id, vdl.cantidad
                          FROM venta_detalle vd JOIN venta_detalle_lote vdl ON vdl.venta_detalle_id = vd.id
                          WHERE vd.venta_id = v_venta LOOP
                    PERFORM pg_temp.stock(v_tienda, ln.lote_id, ln.cantidad, t + interval '8 minutes');
                    INSERT INTO movimiento_inventario_detalle (movimiento_id, producto_id, lote_id, cantidad)
                    VALUES (v_mov, ln.producto_id, ln.lote_id, ln.cantidad);
                END LOOP;
            ELSIF NOT v_credito AND v_first_factor = 1 AND v_first_qty >= 1 AND random() < p_prob_devolucion
                  AND t + interval '30 minutes' <= t_fin THEN
                -- devolucion de una unidad de la primera linea, reembolsada en el mismo turno
                n_dev := n_dev + 1;
                SELECT metodo_pago_id INTO v_metodo FROM venta_pagos WHERE venta_id = v_venta ORDER BY id LIMIT 1;
                v_amt := round(v_first_sub / v_first_qty, 2);
                INSERT INTO devoluciones_venta (venta_id, usuario_id, fecha, motivo, monto_reembolsado, metodo_pago_id, turno_id,
                                                numero_devolucion)
                VALUES (v_venta, v_user, t + interval '30 minutes',
                        (ARRAY['Producto en mal estado', 'Cliente se equivocó de producto', 'Empaque dañado',
                               'Producto próximo a vencer', 'Cliente no quedó conforme'])[1 + floor(random() * 5)::int],
                        v_amt, v_metodo, v_turno, 'D-' || lpad(nextval('seq_numero_devolucion')::text, 8, '0'))
                RETURNING id INTO v_dev;
                INSERT INTO devolucion_venta_detalle (devolucion_id, venta_detalle_id, lote_id, cantidad, reingresa_stock)
                VALUES (v_dev, v_first_det, v_first_lote, 1, random() < 0.8);
                IF (SELECT reingresa_stock FROM devolucion_venta_detalle WHERE devolucion_id = v_dev) THEN
                    PERFORM pg_temp.stock(v_tienda, v_first_lote, 1, t + interval '30 minutes');
                    INSERT INTO movimientos_inventarios (tipo_movimiento, deposito_destino_id, usuario_id, fecha_movimiento,
                                                         observacion, referencia_tipo, referencia_id)
                    VALUES ('ENTRADA', v_tienda, v_user, t + interval '30 minutes', 'Devolución de la venta ' || v_numero,
                            'DEVOLUCION_VENTA', v_dev)
                    RETURNING id INTO v_mov;
                    INSERT INTO movimiento_inventario_detalle (movimiento_id, producto_id, lote_id, cantidad)
                    SELECT v_mov, producto_id, v_first_lote, 1 FROM venta_detalle WHERE id = v_first_det;
                END IF;
            END IF;
        END LOOP;

        IF v_idx < 10 THEN
            UPDATE ps SET vendido = TRUE
            WHERE NOT vendido AND pid IN (SELECT vd.producto_id FROM venta_detalle vd JOIN ventas v ON v.id = vd.venta_id
                                          WHERE v.fecha_venta >= d AND v.fecha_venta < d + 1 AND v.estado = 'COMPLETADA');
        END IF;

        IF v_turno IS NOT NULL THEN
            -- I7. movimientos de caja y abonos de deuda
            IF random() < p_prob_caja AND LEAST(d + time '12:00', v_lim) > d + time '08:30' THEN
                INSERT INTO movimientos_caja (turno_id, usuario_id, tipo, monto, motivo, fecha)
                VALUES (v_turno, v_user, CASE WHEN random() < 0.65 THEN 'EGRESO' ELSE 'INGRESO' END,
                        round((10 + random() * 90)::numeric, 2),
                        (ARRAY['Pago al proveedor de pan', 'Compra de bolsas y cinta de embalaje', 'Reposición de monedas',
                               'Pago de flete', 'Gasto de limpieza', 'Fondo adicional de cambio', 'Retiro de efectivo a bóveda'])
                            [1 + floor(random() * 7)::int],
                        LEAST(d + time '12:07', v_lim));
            END IF;

            FOR s IN 1..2 LOOP
                CONTINUE WHEN random() > 0.55 OR LEAST(d + time '16:00', v_lim) <= d + time '08:30';
                SELECT c.cliente_id, sum(c.saldo) INTO v_cli, v_debt
                FROM cuentas_por_cobrar c WHERE c.estado = 'PENDIENTE' AND c.fecha < d + time '08:00'
                GROUP BY c.cliente_id HAVING sum(c.saldo) > 1
                ORDER BY random() LIMIT 1;
                CONTINUE WHEN v_cli IS NULL;
                v_amt := CASE WHEN random() < 0.5 THEN greatest(round(v_debt * 0.4, 2), 0.01) ELSE v_debt END;
                v_metodo := CASE WHEN random() < 0.75 THEN m_efe ELSE m_qr END;
                INSERT INTO abonos_credito (numero_abono, cliente_id, turno_id, usuario_id, metodo_pago_id, monto, referencia, fecha)
                VALUES ('AB-' || lpad(nextval('seq_numero_abono')::text, 8, '0'), v_cli, v_turno, v_user, v_metodo, v_amt,
                        CASE WHEN v_metodo <> m_efe THEN 'QR-' || lpad((floor(random() * 100000000))::text, 8, '0') END,
                        LEAST(d + time '15:00' + s * interval '11 minutes', v_lim))
                RETURNING id INTO v_abono;
                v_restante := v_amt;
                FOR ln IN SELECT id, saldo FROM cuentas_por_cobrar WHERE cliente_id = v_cli AND estado = 'PENDIENTE'
                          ORDER BY fecha, id LOOP
                    EXIT WHEN v_restante <= 0;
                    v_aplicado := LEAST(ln.saldo, v_restante);
                    INSERT INTO abonos_credito_aplicacion (abono_id, cuenta_id, monto) VALUES (v_abono, ln.id, v_aplicado);
                    UPDATE cuentas_por_cobrar
                    SET saldo = saldo - v_aplicado, estado = CASE WHEN saldo - v_aplicado = 0 THEN 'PAGADA' ELSE 'PENDIENTE' END,
                        updated_at = LEAST(d + time '15:00', v_lim), updated_by = v_username
                    WHERE id = ln.id;
                    v_restante := v_restante - v_aplicado;
                END LOOP;
                n_abonos := n_abonos + 1;
            END LOOP;

            -- I8. cierre del turno (esperado = apertura + ingresos - egresos + efectivo + abonos - reembolsos).
            -- Tambien el de hoy: la caja queda libre para abrir un turno en la demostracion.
            UPDATE turnos_caja tc
            SET fecha_cierre = CASE WHEN k = 0 THEN LEAST(d + time '20:10', v_lim + interval '5 minutes')
                                    ELSE d + time '20:10' END,
                monto_cierre_esperado = x.esperado,
                monto_cierre_declarado = x.esperado + CASE WHEN random() < 0.70 THEN 0
                                                           WHEN random() < 0.5 THEN -round((1 + random() * 7)::numeric, 2)
                                                           ELSE round((1 + random() * 4)::numeric, 2) END,
                estado = 'CERRADO'
            FROM (SELECT t2.id,
                         t2.monto_apertura
                         + COALESCE((SELECT sum(monto) FROM movimientos_caja WHERE turno_id = t2.id AND tipo = 'INGRESO'), 0)
                         - COALESCE((SELECT sum(monto) FROM movimientos_caja WHERE turno_id = t2.id AND tipo = 'EGRESO'), 0)
                         + COALESCE((SELECT sum(vp.monto) FROM venta_pagos vp JOIN ventas v3 ON v3.id = vp.venta_id
                                     WHERE v3.turno_id = t2.id AND v3.estado = 'COMPLETADA' AND vp.metodo_pago_id = m_efe), 0)
                         + COALESCE((SELECT sum(ab.monto) FROM abonos_credito ab WHERE ab.turno_id = t2.id AND ab.metodo_pago_id = m_efe), 0)
                         - COALESCE((SELECT sum(dv.monto_reembolsado) FROM devoluciones_venta dv
                                     WHERE dv.turno_id = t2.id AND dv.metodo_pago_id = m_efe), 0) AS esperado
                  FROM turnos_caja t2 WHERE t2.id = v_turno) x
            WHERE tc.id = x.id;
        END IF;

        -- I9. reposicion con la politica empirica del encargado: punto fijo y cantidad "a ojo" (con la temporada)
        DELETE FROM pos;
        INSERT INTO pos (pid, stock, transito)
        SELECT ps.pid,
               COALESCE((SELECT sum(i.stock_actual) FROM inventarios i JOIN lotes l2 ON l2.id = i.lote_id
                         WHERE l2.producto_id = ps.pid AND (l2.fecha_vencimiento IS NULL OR l2.fecha_vencimiento >= d)), 0),
               COALESCE((SELECT sum(p2.qty) FROM pend p2 WHERE p2.pid = ps.pid), 0)
        FROM ps;

        DELETE FROM pedir;
        INSERT INTO pedir (pid, prov, dep, qty, costo)
        SELECT ps.pid, ps.prov, ps.dep_rec,
               GREATEST(ceil(ps.dem_esp * pg_temp.temporada(ps.cat, d) * ps.ped_dias * (0.7 + 0.7 * random())), 6),
               round(ps.costo0 * (1 + ps.tendencia * v_idx / 30.0)
                     * (1 + CASE WHEN v_idx >= p_dias - 30 THEN ps.alza ELSE 0 END)
                     * (1 + (random() - 0.5) * 0.02)::numeric, 4)
        FROM ps JOIN pos USING (pid)
        WHERE ps.ordenable AND ps.dem_esp > 0
          AND (ps.perfil <> 'F' OR v_idx >= ps.lanzamiento - 12)
          AND pos.stock + pos.transito <= ps.dem_esp * pg_temp.temporada(ps.cat, d) * ps.min_dias
          AND NOT (ps.perfil = 'F' AND pos.transito > 0);

        FOR r IN SELECT DISTINCT prov, dep FROM pedir ORDER BY prov, dep LOOP
            SELECT lt_media, lt_desv INTO pr FROM ps WHERE ps.prov = r.prov LIMIT 1;
            v_lt := GREATEST(1, round(pr.lt_media + pr.lt_desv * pg_temp.randn())::int);
            t := LEAST(d + time '09:00', v_lim);
            v_username := v_compras[1 + (v_idx % 2)];
            INSERT INTO pedidos_proveedor (numero_pedido, proveedor_id, deposito_destino_id, estado, fecha_pedido,
                                           fecha_entrega_estimada, observacion, total, created_by, updated_by, created_at, updated_at)
            VALUES ('PP-' || lpad(nextval('seq_numero_pedido_proveedor')::text, 8, '0'), r.prov, r.dep, 'ENVIADO', d,
                    d + round(pr.lt_media)::int, 'Reposición habitual', 0, v_username, v_username, t, t)
            RETURNING id INTO v_ped;
            FOR lt IN SELECT * FROM pedir WHERE prov = r.prov AND dep = r.dep ORDER BY pid LOOP
                INSERT INTO pedido_proveedor_detalle (pedido_id, producto_id, cantidad_pedida, cantidad_recibida, costo_unitario)
                VALUES (v_ped, lt.pid, lt.qty, 0, lt.costo)
                RETURNING id INTO v_det;
                INSERT INTO pend (pedido, det, pid, qty, costo, llegada, dep, vida, perecedero)
                SELECT v_ped, v_det, lt.pid, lt.qty, lt.costo, d + v_lt, r.dep, ps.vida, ps.perecedero FROM ps WHERE ps.pid = lt.pid;
            END LOOP;
            UPDATE pedidos_proveedor
            SET total = (SELECT sum(cantidad_pedida * costo_unitario) FROM pedido_proveedor_detalle WHERE pedido_id = v_ped)
            WHERE id = v_ped;
            n_pedidos := n_pedidos + 1;
        END LOOP;
    END LOOP;

    -- ================================================================== J. pedidos para la demostracion
    -- J1. Pedido ENVIADO de panetones a Ferrari, sin recibir: se recibe en vivo (numero de lote y vencimiento)
    t := LEAST((current_date - 2) + time '10:15', v_lim);
    INSERT INTO pedidos_proveedor (numero_pedido, proveedor_id, deposito_destino_id, estado, fecha_pedido,
                                   fecha_entrega_estimada, observacion, total, created_by, updated_by, created_at, updated_at)
    VALUES ('PP-' || lpad(nextval('seq_numero_pedido_proveedor')::text, 8, '0'), v_ferrari, v_tienda, 'ENVIADO',
            current_date - 2, current_date, 'Campaña navideña: refuerzo de panetones para la última semana', 0,
            'compras01', 'compras01', t, t)
    RETURNING id INTO v_ped;
    INSERT INTO pedido_proveedor_detalle (pedido_id, producto_id, cantidad_pedida, cantidad_recibida, costo_unitario)
    SELECT v_ped, x.pid, CASE WHEN x.pid = v_demo_pid THEN 48 ELSE 24 END, 0, x.costo
    FROM (SELECT ps.pid,
                 round(COALESCE((SELECT l2.costo_unitario_compra FROM lotes l2 WHERE l2.producto_id = ps.pid
                                 ORDER BY l2.created_at DESC, l2.id DESC LIMIT 1), ps.costo0), 4) AS costo
          FROM ps WHERE ps.cat = 'Panetones' AND ps.prov = v_ferrari
          ORDER BY (ps.pid = v_demo_pid) DESC, ps.rango LIMIT 4) x;
    UPDATE pedidos_proveedor
    SET total = (SELECT sum(cantidad_pedida * costo_unitario) FROM pedido_proveedor_detalle WHERE pedido_id = v_ped)
    WHERE id = v_ped;

    -- J2. Dos borradores (pendientes de confirmar) y uno cancelado, para que la lista tenga todos los estados
    FOR i IN 1..3 LOOP
        SELECT pv.id INTO v_prov FROM proveedores pv
        WHERE pv.nombre_empresa = (ARRAY['Distribuidora Andina', 'Química Brillo', 'Importadora del Pacífico'])[i];
        d := CASE WHEN i = 3 THEN current_date - 20 ELSE current_date END;
        t := LEAST(d + time '11:00', v_lim);
        INSERT INTO pedidos_proveedor (numero_pedido, proveedor_id, deposito_destino_id, estado, fecha_pedido,
                                       fecha_entrega_estimada, observacion, total, created_by, updated_by, created_at, updated_at)
        VALUES ('PP-' || lpad(nextval('seq_numero_pedido_proveedor')::text, 8, '0'), v_prov,
                (SELECT ps.dep_rec FROM ps WHERE ps.prov = v_prov LIMIT 1),
                CASE WHEN i = 3 THEN 'CANCELADO' ELSE 'BORRADOR' END, d,
                CASE WHEN i = 3 THEN d + 5 END,
                CASE WHEN i = 3 THEN 'Cancelado: el proveedor no tenía stock disponible'
                     ELSE 'Pendiente de confirmar cantidades con el proveedor' END,
                0, v_compras[1 + i % 2], v_compras[1 + i % 2], t, t)
        RETURNING id INTO v_ped;
        INSERT INTO pedido_proveedor_detalle (pedido_id, producto_id, cantidad_pedida, cantidad_recibida, costo_unitario)
        SELECT v_ped, ps.pid, GREATEST(ceil(ps.dem_esp * 15), 6), 0, round(ps.costo0 * 1.03, 4)
        FROM ps WHERE ps.prov = v_prov AND ps.ordenable ORDER BY ps.rango LIMIT 4;
        UPDATE pedidos_proveedor
        SET total = (SELECT sum(cantidad_pedida * costo_unitario) FROM pedido_proveedor_detalle WHERE pedido_id = v_ped)
        WHERE id = v_ped;
    END LOOP;

    RAISE NOTICE 'Demo lista: % productos, % ventas (% anuladas, % a credito, % devoluciones), % abonos, % pedidos, % traslados, % bajas por vencimiento, % lineas perdidas por falta de stock.',
        (SELECT count(*) FROM productos), n_ventas, n_anul, n_cred, n_dev, n_abonos, n_pedidos, n_traslados, n_mermas, n_quiebres;
END
$demo$;

ANALYZE;
