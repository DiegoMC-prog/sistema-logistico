package com.tienda.backend.auth.infrastructure.adapter.in.rest;

import com.tienda.backend.auth.infrastructure.config.JwtProperties;
import com.tienda.backend.shared.domain.exception.AccesoDenegadoException;
import org.junit.jupiter.api.Test;
import org.springframework.http.HttpHeaders;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

class CookieRefreshTest {
    private final CookieRefresh cookie = new CookieRefresh(
            new JwtProperties("x".repeat(32), 15, 7), true);

    @Test
    void laCookieNoEsLegibleDesdeJavaScriptNiViajaAOtroSitio() {
        MockHttpServletResponse response = new MockHttpServletResponse();
        cookie.escribir(response, "TOKEN");

        assertThat(response.getHeader(HttpHeaders.SET_COOKIE))
                .startsWith("refresh_token=TOKEN")
                .contains("HttpOnly", "Secure", "SameSite=Strict", "Path=/api/v1/auth", "Max-Age=604800");
    }

    @Test
    void borrarLaCaducaEnElNavegador() {
        MockHttpServletResponse response = new MockHttpServletResponse();
        cookie.borrar(response);

        assertThat(response.getHeader(HttpHeaders.SET_COOKIE)).startsWith("refresh_token=;").contains("Max-Age=0");
    }

    @Test
    void rechazaPeticionesQueElNavegadorMarcaComoDeOtroSitio() {
        MockHttpServletRequest otroSitio = new MockHttpServletRequest();
        otroSitio.addHeader("Sec-Fetch-Site", "cross-site");
        assertThatThrownBy(() -> cookie.exigirMismoOrigen(otroSitio)).isInstanceOf(AccesoDenegadoException.class);

        MockHttpServletRequest propia = new MockHttpServletRequest();
        propia.addHeader("Sec-Fetch-Site", "same-origin");
        assertThatCode(() -> cookie.exigirMismoOrigen(propia)).doesNotThrowAnyException();
        // curl / Postman no envían la cabecera
        assertThatCode(() -> cookie.exigirMismoOrigen(new MockHttpServletRequest())).doesNotThrowAnyException();
    }
}
