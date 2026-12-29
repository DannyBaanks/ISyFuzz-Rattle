```bash
python3 -B lab.py
```

**Regla de oro.** Comprueba el contrato y conserva fuera del alcance del candidato una copia revisada del examen. La última observación de cada caso solo sirve para contrastar el diagnóstico.

Desde la raíz del repo, con Zig 0.16.0 y Python 3.12 en Linux x86_64, la orden inicial reconstruye el generador y compara las 100 muestras registradas. Las llamadas y sus salidas quedan en el directorio indicado por Evidence.

```text
REPLAY reports 100 sample_matches 60 recorded_theorems 20
```

## Validar el lector de evidencia

```bash
python3 -B rattle/fixed32/test_evidence.py -v
```

```text
Ran 6 tests in 0.087s

OK
```

## Comprobar módulos con Rattle

Solo para las fuentes generadas por este laboratorio. Necesitas Linux x86_64 con systemd de usuario, Bubblewrap y la distribución no oficial 0.2.0 en la caché local. El guion `bash rattle/prepare.sh` descarga y comprueba esa versión. **NO PROBADO** desde una descarga nueva en esta distribución. Revisa el guion antes de descargar.

Si dispones de la caché revisada del estudio, asigna a DEPS el directorio stage con deps.sha256, la lógica, los contratos de core y los objetos de biblioteca. Se comprueban los archivos por SHA-256 antes de utilizarlos.

```bash
python3 -B lab.py --live --deps "$DEPS" --case D001
```

```text
LIVE reports 1 sample_matches 1 fresh_theorems 1
```

```bash
python3 -B lab.py --live --deps "$DEPS" --case D004
```

```text
LIVE reports 1 sample_matches 1 fresh_theorems 0
```

Sin --deps, el modo en vivo construye las bibliotecas desde cero. **NO PROBADO** de extremo a extremo en esta distribución. Sin --case se procesan los cien programas. La salida inicial Archived observations siempre describe la cohorte archivada completa.

| Resultado | Cómo interpretarlo |
|---|---|
| REPLAY | Se regeneraron las fuentes y los informes con los vectores guardados |
| LIVE | Se ejecutaron el compilador y el programa seleccionado |
| sample_matches | Coincidencias entre el programa y las 4.100 entradas examinadas por caso |
| recorded_theorems | Teoremas registrados en el estudio de referencia |
| fresh_theorems | Teoremas nuevos del módulo para los casos elegidos |
| Error de integridad | Detén la comparación y revisa la copia de confianza |

## Trampas

D004 coincide en la muestra y contiene un error en otro saldo. Lee prove.stderr y la última fila de observations.stdout en su directorio. No cuentes ese testigo como parte del examen. Usa Python sin -O. La generación de un teorema para el módulo deja pendiente la verificación del ejecutable. Cada corrida usa un directorio nuevo y reutilizar bibliotecas requiere espacio para una copia privada.
