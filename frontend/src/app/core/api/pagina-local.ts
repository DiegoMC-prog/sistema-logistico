import { Signal, computed, signal } from '@angular/core';
import { TAMANOS_PAGINA, tamanoPagina } from '../../shared/ui/page-size';

/**
 * Paginación en el navegador para listas que el backend entrega completas (reportes, deudores, estado de cuenta).
 * Se usa con <app-paginator>: [page]="p.actual()" [size]="p.size()" [totalPages]="p.totalPages()"
 * [totalElements]="p.total()" (pageChange)="p.irA($event)" (sizeChange)="p.cambiarTamano($event)".
 */
export class PaginaLocal<T> {
  private readonly pagina = signal(0);
  readonly size = signal(tamanoPagina(10));
  readonly total = computed(() => this.items()?.length ?? 0);
  readonly totalPages = computed(() => Math.ceil(this.total() / this.size()));
  /** Página mostrada: si la lista se achica (p. ej. tras recargar) no se queda en una página vacía. */
  readonly actual = computed(() => Math.max(0, Math.min(this.pagina(), this.totalPages() - 1)));
  readonly visibles = computed<readonly T[]>(() => {
    const desde = this.actual() * this.size();
    return (this.items() ?? []).slice(desde, desde + this.size());
  });
  /** Hace falta paginador solo si hay más filas que el menor tamaño de página. */
  readonly necesaria = computed(() => this.total() > TAMANOS_PAGINA[0]);

  constructor(private readonly items: Signal<readonly T[] | null | undefined>) {}

  irA(pagina: number): void {
    this.pagina.set(pagina);
  }

  cambiarTamano(size: number): void {
    this.size.set(size);
    this.pagina.set(0);
  }
}
