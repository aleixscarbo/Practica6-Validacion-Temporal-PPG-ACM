# Práctica 6: Caracterización Metrológica de Latencia Digital y Concordancia Temporal en Fotopletismografía (MAX30102 vs. Biopac SS4LA)

Repositorio técnico y base de datos experimental de la **Práctica 6 — Validación temporal PPG**.

* **Institución:** Universidad Veracruzana — Facultad de Instrumentación Electrónica
* **Experiencia Educativa:** Tópicos Avanzados de Ingeniería en Instrumentación Electrónica II: Instrumentación Biomédica (NRC: 16527)
* **Docente:** Dr. Pablo Samuel Luna Lozano
* **Autor:** Aleixs Carbonell Montaño (`ACM`)

---

## 1. Objetivo

Determinar experimentalmente el retardo temporal determinista ($\bar{\tau}_{\text{latencia}}$) y su dispersión (*jitter*, $\sigma_\tau$) entre el sensor fotopletismográfico digital **MAX30102** (interfaz $\text{I}^2\text{C}$ sobre ESP32) y el transductor óptico analógico de referencia **Biopac SS4LA** (unidad MP36), mediante correlación cruzada de la primera derivada ($d\text{PPG}/dt$) en sitios vasculares anatómicamente equivalentes ($N = 6$ voluntarios, 12 registros, $n = 2138$ latidos), validando la compensación metrológica sobre el Tiempo de Llegada del Pulso ($\text{PAT}$).

---

## 2. Configuración de Hardware y Protocolo

### Sistema de Referencia Analógico (Biopac MP36, $f_s = 1000\text{ Hz}$)
* **CH1 (ECG Derivación I, SS2L):** $0.5\text{–}35\text{ Hz}$, ganancia $1000$.
* **CH2 (PPG IR, SS4LA):** acoplamiento AC ($0.5\text{–}35\text{ Hz}$); dedo medio derecho en `REG1`, dedo índice derecho en `REG2`.
* **CH3 (*Trigger* digital):** acoplamiento DC sin filtrado, referencia GND común con ESP32. La computadora del microcontrolador operó exclusivamente con batería para preservar el aislamiento galvánico.

### Sistema Digital Bajo Prueba (ESP32 + MAX30102)
* **Firmware:** `firmware/Firmware_MAX30102_P1_v2.ino`
* **Registros internos:** modo $\text{SpO}_2$ (canal IR de $880\text{ nm}$ procesado), `SAMPLE_AVG = 1`, `SPO2_SR = 400 Hz` ($T_s = 2.5\text{ ms}$), `LED_PW = 411 µs` (18 bits), `LED_IR = 0x28` ($8.0\text{ mA}$ constantes, nivel DC crudo entre $61.5\%$ y $74.5\%$ del rango dinámico sin saturación).
* **Sincronización:** lectura estrictamente por interrupción física `INT` (`PPG_RDY`, GPIO 27) y señal *Trigger* (GPIO 25) en alto desde $n = 0$ durante $121\text{ s}$.

### Cohorte Experimental ($N = 6$)
* **Voluntarios:** 3 hombres y 3 mujeres (`P1_ACM_SUJ01` a `P1_ACM_SUJ06`), edad $21.83 \pm 0.75\text{ años}$ ($21\text{–}23$), longitud de brazo derecho $79.50 \pm 4.14\text{ cm}$ ($75\text{–}87\text{ cm}$).
* **Protocolo por voluntario:** 3 min de estabilización en reposo con mano cubierta por paño oscuro $\rightarrow$ `REG1` ($120\text{ s}$) $\rightarrow$ intercambio de dedos y 60 s de estabilización $\rightarrow$ `REG2` ($120\text{ s}$).

---

## 3. Estructura del Repositorio

```text
├── Bitacora_Sujetos.csv                # Metadatos antropométricos y corriente IR (N = 6)
├── guardar.m                           # Adquisición serial ESP32 -> CSV con verificación de integridad
├── procesamiento_lote_practica6_v2.m   # Pipeline completo en MATLAB (SNR, latencia, jitter, PAT y figuras)
├── firmware/
│   └── Firmware_MAX30102_P1_v2.ino     # Firmware ESP32 con interrupción INT y Trigger sincronizado
├── SUJETOS/
│   └── P1_ACM_SUJ01 ... P1_ACM_SUJ06/  # 36 archivos crudos sin filtrar (.csv, .acq y .txt por REG1/REG2)
├── RESULTADOS/
│   ├── Resultados_Grupo_Practica6_v2.xlsx  # Tablas consolidadas en 5 hojas
│   └── Resumen_Consolidado_P6_v2.csv       # Tabla plana de los 12 registros
├── Figuras_IEEE/                       # 5 figuras a 300 dpi generadas por MATLAB
└── REPORTE TECNICO/                            # Artículo técnico en formato IEEE (PDF, máx. 5 páginas)