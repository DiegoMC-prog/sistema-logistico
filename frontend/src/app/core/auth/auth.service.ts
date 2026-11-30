import { HttpClient, HttpErrorResponse } from '@angular/common/http';
import { Injectable, computed, inject, signal } from '@angular/core';
import { Router } from '@angular/router';
import { Observable, catchError, finalize, map, of, retry, shareReplay, switchMap, tap, throwError, timer } from 'rxjs';
import { API_URL } from '../api/api-url';
import { AccionesCrud, PermisosCrud } from './permisos';
import { CambiarPasswordRequest, LoginRequest, Perfil, TokenResponse } from './auth.models';

/** Claves de versiones anteriores, que guardaban los tokens en localStorage: se borran al arrancar. */
const CLAVES_ANTIGUAS = ['auth.access', 'auth.refresh'];

/**
 * Sesión del usuario.
 *
 * - El access token vive solo en memoria: no se guarda en localStorage, donde cualquier script (un XSS) podría leerlo.
 * - El refresh token lo maneja el navegador en una cookie HttpOnly que el JavaScript no puede leer; se envía sola a
 *   /auth/refresh y /auth/logout. Al recargar la página, {@link restaurarSesion} pide un access token nuevo con ella.
 */
@Injectable({ providedIn: 'root' })
export class AuthService {
  private readonly http = inject(HttpClient);
  private readonly router = inject(Router);

  private readonly _accessToken = signal<string | null>(null);
  private readonly _perfil = signal<Perfil | null>(null);
  private refreshInFlight$: Observable<TokenResponse> | null = null;

  readonly perfil = this._perfil.asReadonly();
  readonly accessToken = this._accessToken.asReadonly();
  readonly isAuthenticated = computed(() => !!this._accessToken());
  readonly passwordTemporal = computed(() => this._perfil()?.passwordTemporal ?? false);

  constructor() {
    try {
      CLAVES_ANTIGUAS.forEach((k) => localStorage.removeItem(k));
    } catch {
      /* almacenamiento no disponible */
    }
  }

  login(req: LoginRequest): Observable<Perfil> {
    return this.http.post<TokenResponse>(`${API_URL}/auth/login`, req).pipe(
      tap((t) => this._accessToken.set(t.accessToken)),
      switchMap(() => this.loadPerfil()),
    );
  }

  /**
   * Al arrancar la app: si la cookie de sesión sigue vigente, recupera el access token y el perfil. Nunca falla;
   * sin sesión, el usuario simplemente queda sin autenticar y los guards lo mandan al login.
   */
  restaurarSesion(): Observable<void> {
    return this.refresh().pipe(
      switchMap(() => this.loadPerfil()),
      map(() => undefined),
      catchError(() => {
        this.clear();
        return of(undefined);
      }),
    );
  }

  /** Carga el perfil desde el backend. */
  loadPerfil(): Observable<Perfil> {
    return this.http.get<Perfil>(`${API_URL}/auth/me`).pipe(tap((p) => this._perfil.set(p)));
  }

  /**
   * Renueva el access token con la cookie del refresh token; las llamadas simultáneas comparten una sola petición.
   * Si otra pestaña acaba de rotar la cookie, esta petición pierde la carrera con un 401: se reintenta una vez,
   * ya con la cookie nueva.
   */
  refresh(): Observable<TokenResponse> {
    this.refreshInFlight$ ??= this.http.post<TokenResponse>(`${API_URL}/auth/refresh`, null).pipe(
      retry({
        count: 1,
        delay: (err) => (err instanceof HttpErrorResponse && err.status === 401 ? timer(300) : throwError(() => err)),
      }),
      tap((t) => this._accessToken.set(t.accessToken)),
      finalize(() => (this.refreshInFlight$ = null)),
      shareReplay(1),
    );
    return this.refreshInFlight$;
  }

  cambiarPassword(req: CambiarPasswordRequest): Observable<Perfil> {
    return this.http
      .post<void>(`${API_URL}/auth/cambiar-password`, req)
      .pipe(switchMap(() => this.loadPerfil()));
  }

  /** Pide el enlace de recuperación. Responde 202 siempre igual, exista o no la cuenta. */
  olvidePassword(identificador: string): Observable<{ mensaje: string }> {
    return this.http.post<{ mensaje: string }>(`${API_URL}/auth/olvide-password`, { identificador });
  }

  /** Fija la contraseña nueva con el token del correo (204). Cierra todas las sesiones del usuario. */
  restablecerPassword(token: string, passwordNueva: string): Observable<void> {
    return this.http.post<void>(`${API_URL}/auth/restablecer-password`, { token, passwordNueva }).pipe(
      tap(() => this.clear()), // las sesiones de este navegador ya no sirven
    );
  }

  /** Cierra la sesión en el backend (que además borra la cookie) y vuelve al login. */
  logout(): void {
    this.http
      .post<void>(`${API_URL}/auth/logout`, null)
      .pipe(catchError(() => of(null)))
      .subscribe(() => {
        this.clear();
        this.router.navigate(['/login']);
      });
  }

  /** Invalida las sesiones de todos los dispositivos y cierra esta. */
  logoutTodas(): Observable<void> {
    return this.http.post<void>(`${API_URL}/auth/logout-todas`, null).pipe(
      tap(() => {
        this.clear();
        this.router.navigate(['/login']);
      }),
    );
  }

  /** Olvida la sesión en esta pestaña sin llamar al backend. */
  clear(): void {
    this._accessToken.set(null);
    this._perfil.set(null);
  }

  hasPermission(permiso: string): boolean {
    return this._perfil()?.permisos.includes(permiso) ?? false;
  }

  /** Acciones permitidas sobre un módulo de CRUD: `protected readonly puede = inject(AuthService).crud(MODULOS.catalogo)`. */
  crud(m: PermisosCrud): AccionesCrud {
    return {
      crear: this.hasPermission(m.crear),
      editar: this.hasPermission(m.editar),
      eliminar: this.hasPermission(m.eliminar),
      activar: this.hasPermission(m.activar),
    };
  }

  hasAnyPermission(permisos: string | readonly string[]): boolean {
    const list = typeof permisos === 'string' ? [permisos] : permisos;
    return list.some((p) => this.hasPermission(p));
  }
}
