package com.tienda.backend.shared.infrastructure.adapter.out.log;

import org.junit.jupiter.api.Test;

import static org.assertj.core.api.Assertions.assertThat;

class RegistroSeguridadLogAdapterTest {

    @Test
    void unSaltoDeLineaNoPermiteFalsificarOtraLineaDelLog() {
        String intento = "pepe\nevento=LOGIN_OK actor=admin";
        assertThat(RegistroSeguridadLogAdapter.limpiar(intento, 150))
                .doesNotContain("\n")
                .isEqualTo("pepe evento=LOGIN_OK actor=admin");
    }

    @Test
    void recortaAlMaximoYAceptaNulos() {
        assertThat(RegistroSeguridadLogAdapter.limpiar("x".repeat(600), 500)).hasSize(500);
        assertThat(RegistroSeguridadLogAdapter.limpiar(null, 10)).isNull();
    }
}
