# iDempiere 13: aprovisionamiento hardened

Rama `13-x86` para **Ubuntu 24.04 LTS (amd64/x86_64)**. Adaptada de `provision_hardened_v6.sh`. Usa OpenJDK 17, PostgreSQL local y el [paquete servidor diario de iDempiere 13](https://sourceforge.net/projects/idempiere/files/v13/daily-server/).

## En el servidor Ubuntu

Con Git instalado:

```bash
git clone --branch 13-x86 --single-branch https://github.com/Carl0gonzalez/idempierePS.git idempierePS-13
cd idempierePS-13
bash provision.sh --help
bash provision.sh --check
```

El precheck informa qué comandos están presentes; no instala nada. El instalador necesita una terminal interactiva y `whiptail`. Si falta, instala `whiptail` con `sudo apt-get update && sudo apt-get install -y whiptail`. Para aprovisionar, ejecuta:

```bash
sudo bash provision.sh
```

## Alcance y precauciones

- **Instalaciones nuevas**, no migraciones ni reanudación de una instalación parcial. Usa un nombre de instancia y un rol de aplicación que no existan en el clúster.
- PostgreSQL local: el script admite 15–18 si el paquete elegido está disponible en APT. Ubuntu 24.04 incluye PostgreSQL 16 en sus repositorios; para otras versiones comprueba los repositorios del servidor. El script no agrega PGDG.
- Revisa los puertos y el resumen antes de confirmar. La unidad systemd coincide con el nombre de la carpeta: por ejemplo, `80_pruebas.service` para `/opt/sas/80_pruebas`.
- Añade una regla SCRAM de loopback para el rol de la aplicación, con respaldo del `pg_hba.conf`. Si el clúster es compartido, conserva la contraseña de `postgres` salvo que hayas planificado rotarla. Usa contraseñas propias, no las sugeridas por el asistente interactivo.
- Trata `idempiereEnv.properties` y sus copias como secretos: el setup usa credenciales de la base. No los subas a Git. Antes de exponer la instancia, revisa firewall, HTTPS y las credenciales predeterminadas de iDempiere.
- Valida primero en un Ubuntu 24.04 de pruebas, con un clúster no compartido. El precheck no sustituye esa prueba.

Después de instalar, ajusta el nombre en estas consultas:

```bash
sudo systemctl status 80_pruebas.service --no-pager
sudo journalctl -u 80_pruebas.service -n 100 --no-pager
```

Las variantes de iDempiere 12 siguen en sus ramas propias. El punto de entrada de esta rama es el `provision.sh` de la raíz.
