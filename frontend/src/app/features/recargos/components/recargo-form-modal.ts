import { Component, ElementRef, inject, OnInit, output, signal, viewChild } from '@angular/core';
import { FormsModule } from '@angular/forms';
import { errorMessage } from '../../../core/api/api-error';
import { Btn } from '../../../shared/ui/button';
import { Icon, IconName } from '../../../shared/ui/icon';
import { Modal } from '../../../shared/ui/modal';
import { Categoria } from '../../categorias/data/categoria.model';
import { CategoriasService } from '../../categorias/data/categorias.service';
import { Producto } from '../../productos/data/producto.model';
import { ProductosService } from '../../productos/data/productos.service';
import { AlcanceRecargo, Recargo } from '../data/recargo.model';
import { RecargosService } from '../data/recargos.service';

/** Activa un recargo por escasez. El porcentaje se escribe en % y viaja como fracción. */
@Component({
  selector: 'app-recargo-form-modal',
  imports: [FormsModule, Btn, Icon, Modal],
  template: `
    <app-modal
      title="Activar recargo por escasez"
      description="Se suma al precio que corresponda (general, por tipo de cliente o por cantidad). El de un producto gana sobre el de su categoría."
      (closed)="closed.emit()"
    >
      <div class="space-y-4 p-5">
        @if (error()) { <p class="alert-error" role="alert">{{ error() }}</p> }

        <div>
          <p class="field-label mb-2" id="alcance-label">Aplicar a</p>
          <div role="radiogroup" aria-labelledby="alcance-label" class="grid grid-cols-2 gap-2">
            @for (o of alcances; track o.id) {
              <button type="button" role="radio" [attr.aria-checked]="alcance() === o.id"
                class="flex items-center gap-3 rounded-xl border p-3 text-left transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-accent"
                [class]="alcance() === o.id ? 'border-accent bg-accent-soft' : 'border-border bg-surface hover:bg-subtle'"
                (click)="cambiarAlcance(o.id)">
                <span class="grid size-9 shrink-0 place-items-center rounded-lg"
                  [class]="alcance() === o.id ? 'bg-accent text-white' : 'bg-subtle text-muted'">
                  <app-icon [name]="o.icono" class="size-4" />
                </span>
                <span class="min-w-0">
                  <span class="block text-sm font-semibold text-ink">{{ o.titulo }}</span>
                  <span class="block text-xs text-muted">{{ o.detalle }}</span>
                </span>
              </button>
            }
          </div>
        </div>

        @if (alcance() === 'PRODUCTO') {
          <div class="flex flex-col gap-2">
            <span class="field-label" id="producto-label">Producto <span class="text-danger">*</span></span>

            @if (seleccionado(); as p) {
              <!-- Producto elegido: queda fijo hasta que se pulse «Cambiar» -->
              <div class="flex items-center gap-3 rounded-xl border border-accent bg-accent-soft p-3">
                <app-icon name="check-circle" class="size-5 shrink-0 text-success-dark" />
                <div class="min-w-0 flex-1">
                  <p class="truncate text-sm font-semibold text-ink" [title]="p.nombre">{{ p.nombre }}</p>
                  <p class="text-xs text-muted">{{ p.categoria.nombre }}</p>
                </div>
                <button appBtn type="button" variant="secondary" (click)="cambiarProducto()">Cambiar</button>
              </div>
            } @else {
              <div class="relative">
                <app-icon name="search" class="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-faint" />
                <input #buscador class="field-input w-full !pl-9" placeholder="Nombre del producto (mínimo 2 letras)"
                  role="combobox" aria-autocomplete="list" aria-controls="productos-lista" aria-labelledby="producto-label"
                  [attr.aria-expanded]="productos().length > 0"
                  [attr.aria-activedescendant]="productos().length > 0 ? 'producto-op-' + activo() : null"
                  [ngModel]="busqueda" (ngModelChange)="buscarProducto($event)" (keydown)="teclado($event)" />
              </div>

              @if (buscando()) {
                <p class="text-xs text-muted" role="status">Buscando…</p>
              } @else if (productos().length > 0) {
                <ul id="productos-lista" role="listbox" aria-labelledby="producto-label"
                  class="max-h-64 space-y-1 overflow-y-auto rounded-xl border border-border bg-surface p-1">
                  @for (p of productos(); track p.id; let i = $index) {
                    <li [id]="'producto-op-' + i" role="option" [attr.aria-selected]="i === activo()"
                      class="flex cursor-pointer items-center gap-3 rounded-lg px-3 py-2 transition"
                      [class]="i === activo() ? 'bg-subtle' : 'hover:bg-subtle'"
                      (mouseenter)="activo.set(i)" (click)="elegir(p)">
                      <span class="grid size-8 shrink-0 place-items-center rounded-lg bg-subtle text-muted">
                        <app-icon name="box" class="size-4" />
                      </span>
                      <span class="min-w-0 flex-1 truncate text-sm font-medium text-ink" [title]="p.nombre">{{ p.nombre }}</span>
                      <span class="shrink-0 rounded-full border border-border px-2 py-0.5 text-[11px] text-muted">{{ p.categoria.nombre }}</span>
                    </li>
                  }
                </ul>
                <p class="text-xs text-muted">
                  {{ productos().length }} {{ productos().length === 1 ? 'resultado' : 'resultados' }}{{ productos().length === limite ? ' (los primeros; afine la búsqueda)' : '' }} · ↑ ↓ para moverse, Enter para elegir
                </p>
              } @else if (busqueda.trim().length >= 2) {
                <p class="rounded-xl border border-dashed border-border p-4 text-center text-sm text-muted">
                  No hay productos activos que coincidan con «{{ busqueda.trim() }}».
                </p>
              }
            }
          </div>
        } @else {
          <label class="flex flex-col gap-2">
            <span class="field-label">Categoría <span class="text-danger">*</span></span>
            <select class="field-input" [(ngModel)]="categoriaId">
              <option [ngValue]="null">Elija una categoría</option>
              @for (c of categorias(); track c.id) {
                <option [ngValue]="c.id">{{ c.nombre }}</option>
              }
            </select>
          </label>
        }

        <label class="flex flex-col gap-2">
          <span class="field-label">Recargo (%) <span class="text-danger">*</span></span>
          <input type="number" min="0.1" max="100" step="0.5" class="field-input" [(ngModel)]="porcentaje" placeholder="Por ejemplo 10" />
          <span class="text-xs text-muted">Un precio de 2,00 con 10 % se cobra 2,20. Se redondea a centavos.</span>
        </label>

        <label class="flex flex-col gap-2">
          <span class="field-label">Motivo <span class="text-danger">*</span></span>
          <textarea class="field-input min-h-20 py-2" maxlength="500" [(ngModel)]="motivo" placeholder="Por ejemplo: desabastecimiento del proveedor por temporada"></textarea>
          <span class="text-xs text-muted">Queda registrado junto con su usuario y la fecha.</span>
        </label>
      </div>
      <div modal-footer>
        <button appBtn variant="secondary" (click)="closed.emit()">Cancelar</button>
        <button appBtn icon="alert" [disabled]="guardando()" (click)="guardar()">{{ guardando() ? 'Activando…' : 'Activar recargo' }}</button>
      </div>
    </app-modal>
  `,
})
export class RecargoFormModal implements OnInit {
  private readonly service = inject(RecargosService);
  private readonly productosService = inject(ProductosService);
  private readonly categoriasService = inject(CategoriasService);
  private readonly buscador = viewChild<ElementRef<HTMLInputElement>>('buscador');

  readonly closed = output<void>();
  readonly saved = output<Recargo>();

  protected readonly alcances: { id: AlcanceRecargo; titulo: string; detalle: string; icono: IconName }[] = [
    { id: 'PRODUCTO', titulo: 'Un producto', detalle: 'Solo el producto elegido', icono: 'box' },
    { id: 'CATEGORIA', titulo: 'Una categoría', detalle: 'Todos sus productos', icono: 'tag' },
  ];
  protected readonly limite = 20;

  protected readonly alcance = signal<AlcanceRecargo>('PRODUCTO');
  protected readonly productos = signal<Producto[]>([]);
  protected readonly seleccionado = signal<Producto | null>(null);
  protected readonly activo = signal(0);
  protected readonly buscando = signal(false);
  protected readonly categorias = signal<Categoria[]>([]);
  protected readonly guardando = signal(false);
  protected readonly error = signal<string | null>(null);

  protected busqueda = '';
  protected categoriaId: number | null = null;
  protected porcentaje: number | null = null;
  protected motivo = '';
  private busquedaTimer: ReturnType<typeof setTimeout> | undefined;

  ngOnInit(): void {
    this.categoriasService.list({ size: 100 }).subscribe({
      next: (p) => this.categorias.set(p.content),
      error: () => this.categorias.set([]),
    });
  }

  protected cambiarAlcance(alcance: AlcanceRecargo): void {
    this.alcance.set(alcance);
    this.error.set(null);
  }

  protected buscarProducto(texto: string): void {
    this.busqueda = texto;
    clearTimeout(this.busquedaTimer);
    const consulta = texto.trim();
    if (consulta.length < 2) {
      this.productos.set([]);
      this.buscando.set(false);
      return;
    }
    this.buscando.set(true);
    this.busquedaTimer = setTimeout(() => {
      this.productosService.list({ search: consulta, estado: 'ACTIVO', size: this.limite }).subscribe({
        next: (p) => {
          // Una respuesta vieja no pisa la de una búsqueda más nueva
          if (this.busqueda.trim() !== consulta) return;
          this.productos.set(p.content);
          this.activo.set(0);
          this.buscando.set(false);
        },
        error: () => {
          this.productos.set([]);
          this.buscando.set(false);
        },
      });
    }, 300);
  }

  /** ↑ ↓ recorren los resultados, Enter elige el resaltado y Escape limpia la búsqueda. */
  protected teclado(e: KeyboardEvent): void {
    const n = this.productos().length;
    if (e.key === 'ArrowDown' && n > 0) {
      e.preventDefault();
      this.activo.update((i) => (i + 1) % n);
      this.mostrarActivo();
    } else if (e.key === 'ArrowUp' && n > 0) {
      e.preventDefault();
      this.activo.update((i) => (i - 1 + n) % n);
      this.mostrarActivo();
    } else if (e.key === 'Enter' && n > 0) {
      e.preventDefault();
      this.elegir(this.productos()[this.activo()]);
    } else if (e.key === 'Escape' && this.busqueda) {
      e.preventDefault();
      e.stopPropagation();
      this.buscarProducto('');
    }
  }

  protected elegir(p: Producto): void {
    this.seleccionado.set(p);
    this.error.set(null);
  }

  /** Vuelve al buscador con el texto anterior y sus resultados, listo para elegir otro. */
  protected cambiarProducto(): void {
    this.seleccionado.set(null);
    setTimeout(() => this.buscador()?.nativeElement.focus());
  }

  private mostrarActivo(): void {
    setTimeout(() => document.getElementById('producto-op-' + this.activo())?.scrollIntoView({ block: 'nearest' }));
  }

  protected guardar(): void {
    const alcance = this.alcance();
    const productoId = this.seleccionado()?.id ?? null;
    if (alcance === 'PRODUCTO' && productoId == null) {
      this.error.set('Elija el producto');
      return;
    }
    if (alcance === 'CATEGORIA' && this.categoriaId == null) {
      this.error.set('Elija la categoría');
      return;
    }
    const pct = Number(this.porcentaje);
    if (!pct || pct <= 0 || pct > 100) {
      this.error.set('El recargo debe estar entre 0,1 % y 100 %');
      return;
    }
    if (!this.motivo.trim()) {
      this.error.set('Indique el motivo del recargo');
      return;
    }
    this.guardando.set(true);
    this.error.set(null);
    this.service
      .crear({
        alcance,
        productoId: alcance === 'PRODUCTO' ? productoId! : undefined,
        categoriaId: alcance === 'CATEGORIA' ? this.categoriaId! : undefined,
        porcentaje: Math.round(pct * 100) / 10000,
        motivo: this.motivo.trim(),
      })
      .subscribe({
        next: (r) => {
          this.guardando.set(false);
          this.saved.emit(r);
        },
        error: (e) => {
          this.guardando.set(false);
          this.error.set(errorMessage(e, 'No se pudo activar el recargo'));
        },
      });
  }
}
