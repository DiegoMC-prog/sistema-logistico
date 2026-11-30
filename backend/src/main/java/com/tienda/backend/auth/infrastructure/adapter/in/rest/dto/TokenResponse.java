package com.tienda.backend.auth.infrastructure.adapter.in.rest.dto;

import com.tienda.backend.auth.application.model.ParTokens;

/** El refresh token no va aquí: viaja solo en la cookie HttpOnly (ver CookieRefresh). */
public record TokenResponse(
        String accessToken,
        String tokenType,
        long expiresIn,
        boolean passwordTemporal
) {
    public static TokenResponse from(ParTokens tokens) {
        return new TokenResponse(tokens.accessToken(), "Bearer", tokens.expiraEnSegundos(), tokens.passwordTemporal());
    }
}
