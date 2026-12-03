/*
  Práctica 6 · ESP32 + MAX30102
  Arduino IDE · Placa: ESP32 Dev Module
  Biblioteca: SparkFun MAX3010x Pulse and Proximity Sensor Library

  MAX30102 VIN -> ESP32 3.3 V
  MAX30102 GND -> ESP32 GND
  MAX30102 SDA -> GPIO 21
  MAX30102 SCL -> GPIO 22
  MAX30102 INT -> GPIO 27
  Trigger OUT  -> GPIO 25

  Monitor serie: 250000 baudios
  P = piloto de 10 segundos
  S = registro de 120 segundos
*/

#include <Wire.h>
#include "MAX30105.h"

MAX30105 sensor;

// ---------- Ajuste óptico ----------
const byte LED_ROJO = 0x2F;  // Mantener fijo
const byte LED_IR   = 0x28;  // Cambiar solo este valor entre pilotos

// ---------- Configuración de la práctica ----------
const int PIN_SDA     = 21;
const int PIN_SCL     = 22;
const int PIN_INT     = 27;
const int PIN_TRIGGER = 25;

const byte DIR_MAX    = 0x57;
const byte SAMPLE_AVG = 1;
const byte LED_MODE   = 2;      // Rojo + infrarrojo
const int SAMPLE_RATE = 400;    // Hz
const int PULSE_WIDTH = 411;    // µs, resolución de 18 bits
const int ADC_RANGE   = 4096;   // nA

static_assert(LED_IR >= 0x1F && LED_IR <= 0x3F,
              "LED_IR fuera del intervalo de la practica");

// ---------- Estado compartido con la interrupción ----------
portMUX_TYPE seguro = portMUX_INITIALIZER_UNLOCKED;

enum Estado { REPOSO, ARMADO, REGISTRANDO, CERRADO };

volatile Estado estado = REPOSO;
volatile bool datoPendiente = false;
volatile bool eventoPerdido = false;
volatile bool guardarEvento = false;
volatile byte triggerEvento = 0;

volatile uint32_t inicioUs = 0;
volatile uint32_t tiempoEventoUs = 0;
volatile uint32_t duracionUs = 0;

// ---------- Estado del programa principal ----------
bool capturaActiva = false;
uint32_t filas = 0;
uint32_t tiempoAnteriorUs = 0;
uint32_t ultimaActividadUs = 0;


// Se ejecuta cuando el MAX30102 indica que hay un nuevo par rojo + IR.
void IRAM_ATTR alLlegarMuestra() {
  portENTER_CRITICAL_ISR(&seguro);

  const uint32_t ahora = micros();

  if (datoPendiente) {
    eventoPerdido = true;
  }

  guardarEvento = false;
  triggerEvento = 0;

  if (estado == ARMADO) {
    // Primera muestra real de la captura.
    inicioUs = ahora;
    digitalWrite(PIN_TRIGGER, HIGH);
    estado = REGISTRANDO;
  }

  if (estado == REGISTRANDO) {
    tiempoEventoUs = ahora - inicioUs;
    guardarEvento = true;

    if (tiempoEventoUs >= duracionUs) {
      // Muestra real de cierre, con Trigger = 0.
      digitalWrite(PIN_TRIGGER, LOW);
      triggerEvento = 0;
      estado = CERRADO;
    } else {
      triggerEvento = 1;
    }
  }

  datoPendiente = true;
  portEXIT_CRITICAL_ISR(&seguro);
}


// Lee registros consecutivos por I2C.
bool leerRegistros(byte registro, byte *destino, size_t cantidad) {
  Wire.beginTransmission(DIR_MAX);
  Wire.write(registro);

  if (Wire.endTransmission(false) != 0) return false;
  if (Wire.requestFrom(DIR_MAX, cantidad) != cantidad) return false;

  for (size_t i = 0; i < cantidad; i++) {
    destino[i] = Wire.read();
  }
  return true;
}


// Cada canal ocupa tres bytes. Los 18 bits útiles forman la cuenta ADC.
uint32_t cuenta18(const byte *b) {
  return ((uint32_t(b[0]) << 16) |
          (uint32_t(b[1]) << 8)  |
           uint32_t(b[2])) & 0x3FFFFUL;
}


// Reinicia la FIFO y deja el sensor midiendo mientras se coloca el dedo.
void prepararSensor() {
  detachInterrupt(digitalPinToInterrupt(PIN_INT));
  digitalWrite(PIN_TRIGGER, LOW);

  sensor.shutDown();
  sensor.clearFIFO();
  sensor.getINT1();
  sensor.getINT2();

  portENTER_CRITICAL(&seguro);
  estado = REPOSO;
  datoPendiente = false;
  eventoPerdido = false;
  guardarEvento = false;
  portEXIT_CRITICAL(&seguro);

  capturaActiva = false;

  attachInterrupt(digitalPinToInterrupt(PIN_INT),
                  alLlegarMuestra, FALLING);

  sensor.wakeUp();
  ultimaActividadUs = micros();
}


void cancelarCaptura(const char *motivo) {
  bool avisar = capturaActiva;
  prepararSensor();

  if (avisar) {
    Serial.print("# ERROR: ");
    Serial.println(motivo);
  }
}


void iniciarCaptura(uint32_t segundos) {
  filas = 0;
  tiempoAnteriorUs = 0;

  Serial.println("Tiempo_us,Trigger,PPG_IR_MAX30102,PPG_RED_MAX30102");
  Serial.flush();

  capturaActiva = true;
  ultimaActividadUs = micros();

  portENTER_CRITICAL(&seguro);
  duracionUs = segundos * 1000000UL;
  estado = ARMADO;
  portEXIT_CRITICAL(&seguro);
}


void setup() {
  Serial.setTxBufferSize(2048);
  Serial.begin(250000);

  pinMode(PIN_TRIGGER, OUTPUT);
  digitalWrite(PIN_TRIGGER, LOW);
  pinMode(PIN_INT, INPUT_PULLUP);

  Wire.begin(PIN_SDA, PIN_SCL);

  if (!sensor.begin(Wire, I2C_SPEED_FAST)) {
    Serial.println("# ERROR: No se detecto el MAX30102. Revisar SDA y SCL.");
    while (true) delay(1000);
  }

  // setup() asigna inicialmente la misma corriente a ambos LED.
  sensor.setup(LED_ROJO, SAMPLE_AVG, LED_MODE,
               SAMPLE_RATE, PULSE_WIDTH, ADC_RANGE);

  // Aquí se ajusta el infrarrojo de forma independiente.
  sensor.setPulseAmplitudeIR(LED_IR);

  sensor.disableFIFORollover();
  sensor.disableAFULL();
  sensor.disableALCOVF();
  sensor.disableDIETEMPRDY();
  sensor.enableDATARDY();

  prepararSensor();

  Serial.println("# MAX30102 listo. Coloca el dedo y espera a que este estable.");
  Serial.printf("# LED rojo = 0x%02X | LED IR = 0x%02X\n", LED_ROJO, LED_IR);
  Serial.println("# Envia P para 10 segundos o S para 120 segundos.");
}


void loop() {
  // Leer comandos únicamente mientras se espera una toma.
  if (!capturaActiva && Serial.available() > 0) {
    char comando = Serial.read();

    if (comando == 'P' || comando == 'p') iniciarCaptura(10);
    if (comando == 'S' || comando == 's') iniciarCaptura(121);
  }

  // Copiar la marca temporal tomada por la interrupción.
  portENTER_CRITICAL(&seguro);
  bool pendiente = datoPendiente;
  bool perdida   = eventoPerdido;
  bool guardar   = guardarEvento;
  byte trigger   = triggerEvento;
  uint32_t t     = tiempoEventoUs;

  datoPendiente = false;
  eventoPerdido = false;
  portEXIT_CRITICAL(&seguro);

  if (perdida) {
    cancelarCaptura("Se perdio una interrupcion. Repetir la toma.");
    return;
  }

  if (!pendiente) {
    if (capturaActiva && micros() - ultimaActividadUs > 100000UL) {
      cancelarCaptura("Sin datos durante 100 ms. Revisar INT en GPIO 27.");
    }
    return;
  }

  ultimaActividadUs = micros();

  // 0x04 a 0x06: puntero de escritura, desbordamiento y puntero de lectura.
  byte punteros[3];

  if (!leerRegistros(0x04, punteros, 3)) {
    cancelarCaptura("Error I2C al consultar la FIFO.");
    return;
  }

  int pendientesFIFO = (punteros[0] + 32 - punteros[2]) & 0x1F;

  if ((punteros[1] & 0x1F) != 0 || pendientesFIFO != 1) {
    cancelarCaptura("FIFO desincronizada. Repetir la toma.");
    return;
  }

  // En modo SpO2, la FIFO entrega primero rojo y después IR.
  byte b[6];

  if (!leerRegistros(0x07, b, 6)) {
    cancelarCaptura("Lectura incompleta del par rojo e IR.");
    return;
  }

  // En reposo también se vacía la FIFO para mantener estable el sensor.
  if (!capturaActiva || !guardar) return;

  uint32_t rojo = cuenta18(b);
  uint32_t ir   = cuenta18(b + 3);

  if (filas > 0) {
    uint32_t intervalo = t - tiempoAnteriorUs;

    if (intervalo < 1500 || intervalo > 3500) {
      cancelarCaptura("Intervalo anomalo entre muestras.");
      return;
    }
  }

  Serial.printf("%lu,%u,%lu,%lu\n",
                (unsigned long)t,
                (unsigned int)trigger,
                (unsigned long)ir,
                (unsigned long)rojo);

  tiempoAnteriorUs = t;
  filas++;

  if (trigger == 0) {
    Serial.printf("# FIN,%lu\n", (unsigned long)filas);
    capturaActiva = false;
    // El sensor sigue midiendo. Se puede iniciar otro piloto con P.
  }
}