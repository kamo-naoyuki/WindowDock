# WindowDock

[English](README.md) · [日本語](README.ja.md) · [简体中文](README.zh.md) · [한국어](README.ko.md) · Español

Reúne ventanas de distintas apps del Mac en pestañas, igual que en un navegador.

![Un espacio de trabajo con una página web, notas y un chat, y una pestaña para cada ventana](docs/images/panes.png)

Un **espacio de trabajo** es un marco con una barra de pestañas. Cada **pestaña** es una ventana real de otra app, y el espacio de trabajo las mueve y cambia de tamaño a la vez. Puedes ver una sola ventana o varias en **paneles**. Las ventanas siguen siendo de sus apps y vuelven a su posición original cuando las liberas o sales de WindowDock.

Las capturas muestran la interfaz en inglés.

**Contenido:** [Instalación](#instalación) · [Primeros pasos](#primeros-pasos) · [Pestañas](#pestañas) · [Paneles](#paneles) · [Espacios de trabajo](#espacios-de-trabajo) · [Aspecto de la barra de pestañas](#aspecto-de-la-barra-de-pestañas) · [Gestos del ratón](#gestos-del-ratón) · [Atajos](#atajos) · [Otros ajustes](#otros-ajustes)

## Instalación

1. En macOS 13 o posterior, descarga el DMG desde [Releases](https://github.com/kamo-naoyuki/WindowDock/releases/latest).
2. Arrastra WindowDock a Aplicaciones y ábrelo.
3. Permite WindowDock en **Ajustes del Sistema → Privacidad y seguridad → Accesibilidad**. Usa este permiso para leer información de las ventanas de otras apps, moverlas, cambiar su tamaño y traerlas al frente.
4. Opcional: permite también la **Grabación de pantalla** para ver vistas previas de las ventanas.

WindowDock es gratuito y de código abierto, así que cualquiera puede revisar su [código fuente](https://github.com/kamo-naoyuki/WindowDock).

<details>
<summary>Compilar desde el código fuente</summary>

Con Xcode Command Line Tools (Swift 5.10 o posterior) instalado, ejecuta:

```sh
git clone https://github.com/kamo-naoyuki/WindowDock.git
cd WindowDock
bash build-app.sh
open dist/WindowDock.app
```

Una app compilada así no se actualiza sola en segundo plano. Para actualizarla, elige **Buscar actualizaciones…** o vuelve a compilarla.

</details>

## Primeros pasos

### 1. Añade ventanas

Arrastra una ventana a la barra de pestañas.

![Una ventana del editor arrastrada a la barra de pestañas; una pestaña tenue indica dónde se añadirá](docs/images/add-window.png)

O haz clic en **+** y elige una ventana abierta, o una app para abrir una ventana nueva.

![La página Nueva pestaña con las ventanas abiertas y las apps instaladas](docs/images/new-tab.png)

### 2. Cambia de una a otra

Haz clic en una pestaña o pulsa **Control+Tab** (siguiente) y **Control+Mayús+Tab** (anterior).

![Un espacio de trabajo con cinco pestañas de distintas apps](docs/images/tabs.png)

### 3. Libéralas

Haz clic en la **×** de una pestaña para sacar su ventana del espacio de trabajo. La ventana sigue abierta. Si prefieres cerrarla, elige **Ajustes → Al pulsar el botón × de una pestaña → Cerrar ventana**.

## Pestañas

### Ver todas las pestañas a la vez

Mantén pulsado **Control+Mayús** un momento para ver miniaturas de las demás pestañas. Pulsa un número, o elige una con las flechas y suelta las teclas.

![Miniaturas numeradas de las demás pestañas sobre el espacio de trabajo](docs/images/tab-overview.png)

<details>
<summary>Detalles</summary>

- Sin soltar Control+Mayús, pulsa el número que aparece en una miniatura o haz clic en ella. La décima es el 0.
- Tras elegir una miniatura con las flechas, pulsa Retorno o suelta las teclas para cambiar a ella. Esc cierra las miniaturas sin cambiar.
- Las miniaturas de ventanas que están en otro escritorio muestran el mismo icono de rectángulos superpuestos que sus pestañas.
- Desactiva las miniaturas o cambia cuánto hay que mantener pulsadas las teclas en los ajustes de **Atajos de teclado**.

</details>

### Vista previa de una pestaña

Coloca el puntero sobre una pestaña para ver una vista previa de su ventana. En **Ajustes** puedes desactivarla o cambiar el retardo, y también hacer que baste con señalar una pestaña para cambiar a ella.

![Al señalar la pestaña Trip budget aparece una miniatura de su ventana](docs/images/tab-preview.png)

### Buscar una pestaña por su nombre

Pulsa **⌘F** y escribe el nombre de una app, una ventana o un espacio de trabajo. Pulsa Retorno para ir al primer resultado.

![El panel de búsqueda con las pestañas del espacio de trabajo](docs/images/find-window.png)

<details>
<summary>Detalles</summary>

- **⌘F** busca entre las pestañas registradas. Para buscar también otras ventanas y apps, activa **Ajustes → Incluir ventanas sin registrar y apps en Buscar ventana**.
- La página de **+** tiene la misma búsqueda y siempre las incluye. Cada resultado indica su tipo:
  - **Pestaña registrada**: cambia a ella.
  - **Ventana sin registrar**: la añade.
  - **App en ejecución**: abre una ventana nueva, aunque se haya cerrado la última de la app.
  - **App sin abrir**: abre la app y añade su ventana.

</details>

### Agrupar pestañas por app

Deja una sola pestaña por app y señala su icono para elegir una ventana. Activa **Ajustes → Agrupar pestañas por icono de app y elegir una ventana al pasar el cursor**.

![Al señalar el icono del navegador se muestran sus dos ventanas](docs/images/group-by-app.png)

<details>
<summary>Detalles</summary>

**Iconos**

- Haz clic una vez en un icono para traer al frente la ventana de la app: la seleccionada o visible o, si no hay, la que usaste más recientemente. En la lista, una barra en el borde izquierdo marca esa ventana.
- Arrastra un icono por la barra de pestañas para mover juntas todas sus pestañas. Su orden en la lista no cambia.
- El icono muestra un altavoz cuando alguna ventana de la app reproduce audio. El icono en sí no muestra ninguna miniatura.

**La lista de ventanas**

- Haz clic en un nombre para cambiar a esa ventana, o señálalo para ver una vista previa. La **×** y el clic derecho funcionan como en una pestaña normal; aquí, las pestañas de la izquierda o la derecha son las demás ventanas de esa app que aparecen antes o después en la lista.
- Arrastra un nombre fuera de la lista para mover solo esa ventana a un panel, a otro espacio de trabajo o fuera del espacio de trabajo.
- Los nombres ocupan hasta tres líneas y las pestañas se reparten en más filas. Si no caben en la pantalla, usa **‹ / ›** para cambiar de página.

**Con pestañas combinadas**

- Las pestañas que combinan paneles comparten un icono de pila aparte. Señálalo para elegir una disposición y luego seleccionarla o liberarla entera.
- Las ventanas de una pestaña combinada siguen apareciendo atenuadas en la lista de su app. Solo se abren junto con su pestaña combinada.

Si prefieres mantener pestañas separadas, pero con las de cada app una al lado de otra, activa **Ajustes → Mantener juntas las pestañas de la misma app**. Se reúnen junto a la pestaña de la app que esté más a la izquierda y conservan su orden. Las pestañas fijadas siguen al principio y se agrupan aparte; las combinadas no se separan.

</details>

### Renombrar, fijar, cerrar y ordenar

Haz clic derecho en una pestaña para:

- **Renombrarla** con **Renombrar pestaña…**. El título de la ventana no cambia. **Usar el título de la ventana** lo deshace.
- **Fijarla** al principio de la barra de pestañas.
- **Liberar o cerrar** las pestañas de su izquierda, las de su derecha o todas las demás.

Para ordenar las pestañas por app o por título de ventana, usa **Ordenar pestañas** en la barra de menús.

### Más sobre las pestañas

- Suelta un archivo o texto en la ventana de otra pestaña: arrástralo sobre la pestaña, espera a que aparezca la ventana y suéltalo allí, como en las carpetas que se abren automáticamente en el Finder.
- Las pestañas muestran un altavoz mientras su ventana reproduce audio (macOS 14.4 o posterior). En Chrome y otros navegadores Chromium se distingue cada ventana. Se desactiva en **Ajustes**.
- Desplázate sobre la barra de pestañas para cambiar de pestaña (opcional), o hazlo con Mayús para reordenarlas.
- Al hacer clic en una ventana, o en su app en el Dock, también se selecciona su pestaña.
- Un ⚠︎ naranja en la barra de pestañas indica que algo requiere atención, por ejemplo una ventana que no cabe en su panel. Señálalo para leer el mensaje. Los paneles y las ventanas conservan su tamaño.

## Paneles

### Dividir un espacio de trabajo

Haz clic derecho en la pestaña activa y elige **Panel → Dividir a izquierda y derecha**. Arrastra el divisor para cambiar el tamaño de los paneles.

![Dos ventanas una al lado de otra en un espacio de trabajo](docs/images/split.png)

Puedes volver a dividir los paneles, hasta 4×4, como en la imagen del principio de esta página.

<details>
<summary>Detalles</summary>

- Para fijar una proporción exacta, haz clic derecho en un divisor y elige una, como **70 : 30**. Solo cambian los paneles que tiene a los lados. Para ajustar todas las columnas o filas a la vez, haz clic derecho en el número de columnas o filas, a la derecha de la barra de pestañas, o usa **Panel → Proporción izquierda y derecha** en el menú de una pestaña. **Otra proporción…** admite cualquiera, como 50:30:20.
- La proporción se muestra mientras arrastras un divisor. Para que se detenga en proporciones exactas como 1:1 o 1:2, activa **Ajustes → Ajustar los divisores de paneles a proporciones exactas** (desactivado por defecto). Mantén pulsada ⌘ para arrastrar libremente.
- Haz doble clic en un divisor para igualar los paneles. En **Ajustes** puedes desactivarlo o cambiar el grosor del divisor.
- Fija un panel para que siga a la vista mientras cambias de pestaña.
- Un panel no se reduce por debajo del tamaño mínimo de la ventana que muestra. Las ventanas de las pestañas en segundo plano no influyen.
- Con **Al mover una ventana directamente → Mover el espacio de trabajo con ella**, también puedes arrastrar el borde interior de una ventana para mover el divisor.

</details>

### Combinar paneles en una pestaña

Haz clic en el botón de pila, a la derecha de las pestañas, para convertir los paneles visibles en una sola pestaña. Haz clic en ella más tarde para volver a la misma división; pulsa de nuevo el botón para separarla.

![Tres ventanas combinadas en la primera pestaña](docs/images/combined-tab.png)

## Espacios de trabajo

- **Usa varios.** Puedes renombrarlos, unirlos y mover pestañas entre ellos. En **Ajustes** eliges si una pestaña que sueltas fuera de su espacio de trabajo se libera, cierra su ventana o crea un espacio de trabajo nuevo.
- **Muévelo todo a la vez.** Al mover, cambiar de tamaño o maximizar un espacio de trabajo, sus ventanas lo acompañan. Cuando mueves una ventana directamente, el espacio de trabajo se mueve con ella o la ventana vuelve a su panel; elígelo en **Al mover una ventana directamente**.
- **Recupéralos la próxima vez.** WindowDock puede restaurar tus espacios de trabajo y pestañas al abrirse. En **Ajustes** eliges si quieres confirmarlo antes, restaurar automáticamente las ventanas abiertas que coincidan o empezar de cero.
- **Añade ventanas nuevas automáticamente.** Elige las apps cuyas ventanas nuevas se unirán a un espacio de trabajo. WindowDock cambia a sus pestañas salvo que desactives **Ajustes → Cambiar a las pestañas de las ventanas añadidas automáticamente**.

<details>
<summary>Ajustar un espacio de trabajo a un borde de la pantalla</summary>

Con **Ajustes → Ajustar el espacio de trabajo a los bordes de la pantalla** activado (lo está de forma predeterminada), arrastra la barra de título del espacio de trabajo al borde izquierdo o derecho para ocupar media pantalla, o al borde superior para ocupar toda el área disponible. Antes de soltar aparece una vista previa translúcida.

Con **Al mover una ventana directamente → Mover el espacio de trabajo con ella**, arrastrar una de sus ventanas a un borde también ajusta el espacio de trabajo. Vuelve a alejar esa ventana para recuperar el tamaño anterior.

</details>

<details>
<summary>Ventanas en otros escritorios</summary>

- Al ir a otro escritorio que contiene ventanas de un espacio de trabajo, este aparece también allí con las mismas pestañas. Sus paneles muestran las ventanas de ese escritorio.
- Un icono de rectángulos superpuestos marca las pestañas cuya ventana está en otro escritorio. Al seleccionar una, cambias a ese escritorio.
- El espacio de trabajo desaparece de un escritorio cuando ya no queda allí ninguna de sus ventanas. Si lo cierras en cualquier escritorio, se cierra en todos.
- **+** y la restauración de pestañas también encuentran ventanas en otros escritorios.
- WindowDock también funciona con Organizador Visual.

</details>

<details>
<summary>Imágenes y vídeos a pantalla completa</summary>

Usa el botón de pantalla completa del visor como siempre. De forma predeterminada, WindowDock no interfiere con la pantalla completa, tampoco en un segundo monitor. Sal de la pantalla completa para volver a usar la ventana en su espacio de trabajo.

</details>

## Aspecto de la barra de pestañas

### Posición

Coloca la barra de pestañas en cualquier borde del espacio de trabajo. En **Ajustes** están la posición predeterminada para los espacios de trabajo nuevos y el ancho de las barras verticales; los espacios de trabajo guardados conservan su posición.

![La barra de pestañas a la izquierda del espacio de trabajo](docs/images/side-tabs.png)

### Colores

Activa **Ajustes → Colorear las pestañas según la app** para dar a las pestañas de cada app un color parecido al de su icono.

![Pestañas coloreadas según la app](docs/images/tab-colors.png)

Las apps con iconos negros, blancos o grises reciben otros colores. Para que los colores de las apps de un espacio de trabajo se diferencien más, elige **Ajustes → Colores de las pestañas → Fáciles de distinguir entre apps**. Una pestaña que combina ventanas de una sola app usa el color de esa app.

### Panda

Activa **Ajustes → Mostrar un panda en la pestaña seleccionada** y un pequeño panda dormirá allí la siesta; cuando cambies de pestaña, irá caminando hasta ella.

![Un panda dormido en la pestaña seleccionada](docs/images/panda.png)

<details>
<summary>Qué más hace el panda</summary>

Respira entre Zs flotantes y de vez en cuando se despierta para mirar a su alrededor. Si una barra lateral es estrecha y no cabe junto al icono, la pestaña se hace más alta y el panda duerme debajo. Cuando la barra de pestañas se oculta, se queda un instante, salta y se desvanece. «Reducir movimiento» desactiva estas animaciones.

</details>

### Nombres, iconos y ocultación

Todo esto está en **Ajustes**. También puedes compactar la barra de pestañas, mostrar solo los iconos, usar dos filas cuando hay muchas pestañas y ajustar la opacidad de la barra.

| Ajuste | Qué hace | Valor inicial |
|---|---|---|
| **Acortar prefijos comunes en nombres de pestañas de la misma app** | Acorta el comienzo que comparten las pestañas de una app para que se vea la parte que cambia | Activado |
| **Atenuar los iconos detrás de los nombres de ventana (mostrar nombres más largos)** | Dibuja el icono tenue detrás del nombre. Su intensidad se cambia en **Opacidad de los iconos atenuados** (35 %) | Desactivado |
| **Ocultar los iconos de las pestañas (mostrar solo nombres de ventana)** | Muestra solo los nombres. Desactiva las pestañas de solo icono y los iconos atenuados | Desactivado |
| **Mostrar el botón × solo en la pestaña seleccionada** | Deja la **×** en la pestaña seleccionada en lugar de en la que está bajo el puntero | Desactivado |
| **Tiempo antes de ocultar la barra de pestañas (segundos)…** | Cuánto tiempo sigue visible una barra que se oculta automáticamente | 0,8 s después de apartar el puntero y 1,5 s después de cambiar de pestaña |

<details>
<summary>Detalles</summary>

- Señala una pestaña para ver su nombre completo, aunque estés usando otra app.
- Un nombre largo ocupa el espacio de la **×** mientras está oculta. Las pestañas fijadas nunca muestran la **×**.
- Los prefijos se acortan entre palabras y se conservan al menos sus dos últimos caracteres. No cuentan las letras o cifras que coinciden por casualidad dentro de una palabra.
- Los iconos atenuados también se aplican a los nombres de la lista de una app agrupada. Las pestañas fijadas y las de solo icono conservan sus iconos normales.
- Las pestañas fijadas conservan su icono aunque los iconos estén ocultos.
- Una barra que se oculta automáticamente también aparece un momento cuando cambias a la ventana de otra pestaña desde el Dock o haciendo clic en ella. También se puede ajustar cuánto tarda en aparecer al señalar el borde donde está (o la barra de menús, si está activado).

</details>

## Gestos del ratón

Activa **Usar gestos del ratón** en **Ajustes → Gestos del ratón…**. Después, mantén pulsado el botón derecho sobre un espacio de trabajo, arrastra y suelta.

| Arrastre | Acción |
|---|---|
| ← / → | Pestaña anterior / siguiente |
| ↑ | Pestaña usada anteriormente |
| ↓ | Nueva pestaña |
| ↑← / ↑→ | Espacio de trabajo anterior / siguiente |

En la misma ventana puedes cambiarlos o asignar gestos a otras acciones.

<img src="docs/images/mouse-gestures.png" alt="La ventana de ajustes de gestos del ratón" width="480">

<details>
<summary>Detalles</summary>

- Cada acción puede tener un gesto de uno o dos trazos. Las demás acciones incluyen cambiar de panel, buscar una ventana, añadir o liberar ventanas, minimizar o maximizar el espacio de trabajo, fijar una pestaña o un panel, dividir un panel y quitar todas las divisiones.
- Un clic derecho sin arrastrar sigue abriendo el menú contextual al soltar el botón.
- Mantén pulsada ⌘, ⌥, ⌃ o ⇧ para arrastrar con el botón derecho dentro de una app como siempre.

</details>

## Atajos

| Teclas | Acción |
|---|---|
| **Control+Tab** / **Control+Mayús+Tab** | Pestaña siguiente / anterior |
| Mantener **Control+Mayús** | Mostrar miniaturas de las demás pestañas |
| **Control+Mayús+1–9**, **0** | Cambiar a una pestaña por su número |
| **Control+Mayús+Suprimir** | Pestaña usada anteriormente |
| **⌘F** | Buscar una pestaña |

Puedes cambiarlos y definir atajos para paneles y espacios de trabajo en los ajustes de **Atajos de teclado**.

## Otros ajustes

- **Idioma:** inglés, japonés, chino, coreano o español. Reinicia WindowDock después de cambiarlo.
- **Pestañas nuevas:** coloca las pestañas que añades al final o después de la seleccionada. Las ventanas añadidas automáticamente siempre van al final.
- **Inicio de sesión:** abre WindowDock automáticamente al iniciar sesión.
- **Actualizaciones:** elige si quieres buscarlas, y descargarlas e instalarlas, automáticamente. Después de actualizar, **Novedades** muestra los cambios; puedes abrirlo cuando quieras desde el menú **WindowDock** o desactivar su apertura en **Ajustes**.

[MIT License](LICENSE)
