-- Deteccion de reuso del refresh token. Al rotar, el hash anterior se guarda: si alguien lo presenta despues del
-- margen de gracia, el token fue copiado (robado) y se cierran todas las sesiones del usuario.
ALTER TABLE sesiones ADD COLUMN refresh_token_hash_anterior VARCHAR(64);
ALTER TABLE sesiones ADD COLUMN rotada_at TIMESTAMP;

CREATE INDEX idx_sesiones_refresh_token_hash_anterior ON sesiones(refresh_token_hash_anterior);
