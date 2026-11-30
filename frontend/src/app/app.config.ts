import { provideHttpClient, withInterceptors } from '@angular/common/http';
import { ApplicationConfig, inject, provideAppInitializer, provideBrowserGlobalErrorListeners } from '@angular/core';
import { PreloadAllModules, provideRouter, withPreloading } from '@angular/router';

import { routes } from './app.routes';
import { authInterceptor } from './core/auth/auth.interceptor';
import { AuthService } from './core/auth/auth.service';
import { toastInterceptor } from './core/ui/toast.interceptor';

export const appConfig: ApplicationConfig = {
  providers: [
    provideBrowserGlobalErrorListeners(),
    // Las pantallas se descargan en segundo plano tras la carga inicial: al navegar ya estan listas
    provideRouter(routes, withPreloading(PreloadAllModules)),
    provideHttpClient(withInterceptors([toastInterceptor, authInterceptor])),
    // El access token solo vive en memoria: al cargar la pagina se recupera con la cookie de sesion (si la hay)
    // antes de que los guards decidan si mandar al login
    provideAppInitializer(() => inject(AuthService).restaurarSesion()),
  ],
};
