package com.tienda.backend.shared.infrastructure.adapter.out.log;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class RegistroSeguridadLogAdapterTest {

    @Test
    void unUsuarioMaliciosoNoPuedeFalsificarOtroEventoNiOtraLinea() {
        String intento = "pepe\nevento=LOGIN_OK actor=admin";
        String campo = RegistroSeguridadLogAdapter.campo(intento, 150);

        assertThat(campo)
                .isEqualTo("pepe%0Aevento%3DLOGIN_OK%20actor%3Dadmin")
                .doesNotContain("evento=", " ", "\n");
    }

    @Test
    void elDetalleSigueLegibleSinPermitirClavesFalsas() {
        String detalle = RegistroSeguridadLogAdapter.detalle("GET /api/x\" evento=LOGIN_OK\r\n");

        assertThat(detalle).isEqualTo("GET /api/x%22 evento%3DLOGIN_OK%0D%0A");
        assertThat(RegistroSeguridadLogAdapter.detalle("correo: a@x.com -> b@x.com")).isEqualTo("correo: a@x.com -> b@x.com");
    }

    @Test
    void valoresNormalesNoCambianYLosVaciosSonGuion() {
        assertThat(RegistroSeguridadLogAdapter.campo("cajero01", 150)).isEqualTo("cajero01");
        assertThat(RegistroSeguridadLogAdapter.campo("juan@tienda.local", 150)).isEqualTo("juan@tienda.local");
        assertThat(RegistroSeguridadLogAdapter.campo("2001:db8::1", 45)).isEqualTo("2001:db8::1");
        assertThat(RegistroSeguridadLogAdapter.campo(null, 10)).isEqualTo("-");
        assertThat(RegistroSeguridadLogAdapter.campo("x".repeat(600), 150)).hasSize(150);
    }
}
