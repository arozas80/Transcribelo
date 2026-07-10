# Transcríbelo

Una aplicación de **dictado de voz 100% local** y sin suscripciones para macOS. 
Presiona **Option + Space** (Alt + Espacio), habla, y tus palabras se escribirán automáticamente en cualquier aplicación que tenga el foco del cursor. 
Desarrollada utilizando [whisper.cpp](https://github.com/ggml-org/whisper.cpp) con aceleración de GPU Metal en procesadores Apple Silicon.

**Tus datos no salen de tu Mac.** El audio se captura y se transcribe localmente en tu computadora; sin servidores en la nube, sin suscripciones y sin enviar telemetría.

---

## Requisitos

- macOS 14.0 o superior (Sonoma / Sequoia / Tahoe)
- Procesadores Apple Silicon (M1, M2, M3, M4, etc.) recomendados para aceleración por GPU Metal (en procesadores Intel funciona utilizando la CPU).
- ~200 MB de espacio libre en disco para el modelo por defecto.
- Herramientas de línea de comandos de macOS (solo si vas a compilar la aplicación desde el código fuente): ejecuta `xattr -p` o `xcode-select -p` para comprobar.

---

## Opción 1: Instalación Rápida (Para usuarios)

Si deseas descargar la aplicación directamente y usarla en tu Mac sin tener que compilar el código:

### 1. Descarga la aplicación
1. Ve a la sección de **Releases** (Lanzamientos) en la barra lateral derecha de este repositorio de GitHub.
2. Descarga el archivo comprimido `Transcribelo.app.zip`.
3. Descomprímelo y arrastra `Transcribelo.app` a tu carpeta de **/Aplicaciones**.

### 2. Evitar la advertencia de seguridad de macOS (Cuarentena de Gatekeeper)
Dado que la aplicación se firma de forma local (firma ad-hoc) y no a través de una cuenta de pago de Apple Developer, macOS la bloqueará temporalmente diciendo que "está dañada" o "no se puede verificar el desarrollador".

Para solucionar esto de manera segura, abre la aplicación **Terminal** en tu Mac (búscala en Spotlight con Cmd+Espacio) y ejecuta el siguiente comando:

```sh
xattr -d com.apple.quarantine /Applications/Transcribelo.app
```

Una vez ejecutado, podrás abrir la aplicación de manera normal haciendo doble clic sobre ella en la carpeta de Aplicaciones.

### 3. Descargar el modelo e Iniciar
La primera vez que abras la aplicación, verás un icono de micrófono en la barra de menú superior.
1. Haz clic en el icono del micrófono y selecciona **Configuración…** (o haz clic en "Descargar modelo…").
2. Ve a la pestaña **Modelos** y descarga el modelo **Recomendado (Small Q5_1)** o el **Rápido (Base Q5_1)**.
3. ¡Listo! Ya puedes pulsar tu atajo para empezar a dictar.

---

## Opción 2: Compilación desde el Código Fuente (Para desarrolladores)

Si prefieres compilar la aplicación tú mismo desde la terminal de tu Mac, sigue estos pasos:

### 1. Clonar whisper.cpp
Clona el repositorio de whisper.cpp en la raíz de este proyecto:

```sh
git clone https://github.com/ggml-org/whisper.cpp.git
```

### 2. Compilar las librerías estáticas de whisper.cpp
Ejecuta el script de compilación para whisper.cpp:

```sh
scripts/build_whisper.sh
```

Este script configura CMake con Metal habilitado (`-DGGML_METAL=ON`), compila las librerías estáticas (`libwhisper.a` y backends `libggml*.a`) para la arquitectura `arm64`, e integra los recursos de Metal en un archivo autónomo `Resources/ggml-metal.metal` dentro de la aplicación.

### 3. Descargar el modelo por defecto
Descarga el modelo inicial para las transcripciones ejecutando:

```sh
scripts/download_model.sh ggml-small-q5_1
```

Este script descargará el modelo `ggml-small-q5_1.bin` (~190 MB, multilenguaje, compatible con 99 idiomas) y lo guardará en la ruta de soporte de la aplicación: `~/Library/Application Support/Transcribelo/models/`.

### 4. Compilar la aplicación Swift
Compila y ensambla el paquete final de la aplicación:

```sh
./build.sh
```

Esto generará la aplicación compilada en `build/Transcribelo.app`.

### 5. Ejecutar la aplicación
Ejecuta el siguiente comando para abrirla:

```sh
open build/Transcribelo.app
```

---

## Configuración de Permisos en macOS

La primera vez que uses el atajo de teclado (**Option + Space**), macOS te solicitará otorgar los siguientes permisos en **Ajustes del Sistema → Privacidad y seguridad**:

1. **Micrófono** — Obligatorio para poder capturar tu voz.
2. **Accesibilidad** — Obligatorio para poder escribir y pegar el texto transcrito directamente en otras aplicaciones.
3. **Monitorización de entrada** — Solo es necesario si decides configurar la tecla **Fn (🌐)** como atajo para activar la transcripción.

Si por algún motivo la transcripción no aparece al dictar, ve al menú de la aplicación (icono en la barra de menús) → **Configuración → Permisos** para verificar el estado en tiempo real y abrir el panel correspondiente en los Ajustes del Sistema con un solo clic.

---

## Configuración y Opciones

Desde la ventana de **Configuración**, puedes personalizar las siguientes opciones:
- **Idioma:** Detección automática de idioma o fijarlo a uno específico (Español, Inglés, Francés, Alemán, Portugués, Italiano).
- **Atajo de teclado:** Option+Espacio (por defecto), doble toque a la tecla Option (⌥⌥), Control+Espacio, Fn (🌐), o Fn + Espacio.
- **Aceleración GPU (Metal):** Habilitada por defecto en procesadores Apple Silicon para una transcripción instantánea.
- **Inserción de texto:** Simulación de pulsaciones de teclas (preserva el portapapeles) o pegado rápido desde el portapapeles.
- **Iniciar al arrancar:** Abre la aplicación automáticamente al encender tu Mac (es recomendable que la aplicación esté copiada en `/Applications` para que esta función sea estable).
- **Modelos:** Permite descargar, cambiar o eliminar diferentes modelos de Whisper según tus necesidades de velocidad o precisión.

---

## Funcionamiento Interno

El flujo de procesamiento de la aplicación es local y sigue este esquema:
```
Atajo de teclado (Carbon Hotkey o CGEventTap para Fn/Doble tap)
  → Captura mediante AVAudioEngine → Conversión a 16 kHz mono Float32
  → Detección de Silencio (VAD) basada en energía para segmentar frases
  → Procesamiento local con whisper_full (Acelerado con Metal GPU en Apple Silicon)
  → Inyección de texto simulando eventos de teclado Unicode en la aplicación activa
```

---

## Despliegue en Producción (Uso Diario)

Para usar la aplicación en tu día a día si la compilaste desde el código fuente, cópiala a tu carpeta de aplicaciones del sistema:

```sh
cp -R build/Transcribelo.app /Applications/Transcribelo.app
open /Applications/Transcribelo.app
```

Una vez instalada en `/Applications`, puedes activar la opción **Abrir Transcríbelo al iniciar sesión** en la pestaña General de la configuración.