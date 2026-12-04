# mkContainer — контейнер как отдельный флейк, собираемый extra-container.
#
# Возвращает два куска, которые кладутся в два разных места:
#
#   extra  — то, что уходит в  extra-container.lib.buildContainers { config = ...; }
#   host   — NixOS-модуль для ХОСТА: каталоги состояния + vhost для easynginx
#
# Ключевое отличие от старого mkWebContainer:
#   * контейнер НЕ объявляется в nixosConfigurations хоста — хост его не пересобирает;
#   * в контейнер уходят только bind-mount'ы, права ставит САМ контейнер при активации;
#   * host-модуль только СОЗДАЁТ каталоги (если их нет) и никогда не меняет права
#     существующих — поэтому tmpfiles-драка за владельца больше невозможна.
{ lib, ... }:
{
  # имя контейнера = имя сервиса nixos-container
  name,

  # "172.72.55" -> хост .1, контейнер .2. Статично и предсказуемо.
  addressPrefix,

  # Версия состояния. Пиннится сознательно: дефолт nixpkgs меняется вместе с каналом,
  # и тогда state-миграции прилетают сами собой.
  stateVersion ? "26.05",

  # Пользователь внутри контейнера, которому принадлежат каталоги состояния.
  owner ? "root",

  # Порт веб-сервиса внутри контейнера. null = vhost не создаётся.
  httpPort ? null,

  # Каталоги состояния: биндятся из /srv/container-data/<name><dir>
  stateDirs ? [ ],

  # extraBinds.postgres = true -> монтирует сокет postgres с хоста
  extraBinds ? {
    postgres = false;
  },

  # в какую зону easynginx класть vhost
  isPublic ? false,

  # сам модуль NixOS внутри контейнера
  config,
}:
let
  containerIp = "${addressPrefix}.2";
  hostIp = "${addressPrefix}.1";
  zone = if isPublic then "public" else "private";
  hostDir = "/srv/container-data/${name}";

  stateDirBinds = lib.listToAttrs (
    map (dir: {
      name = dir; # путь внутри контейнера, напр. /var/lib/gitea
      value = {
        hostPath = "${hostDir}${dir}";
        isReadOnly = false;
      };
    }) stateDirs
  );

  binds =
    stateDirBinds
    // lib.optionalAttrs (extraBinds.postgres or false) {
      "/var/run/postgresql" = {
        hostPath = "/var/run/postgresql";
        isReadOnly = false;
      };
    };

  # что хост обязан создать. Только сами каталоги, без рекурсии.
  dirsToCreate = [ hostDir ] ++ map (dir: "${hostDir}${dir}") stateDirs;

  containerModule = { lib, ... }: {
    imports = [ config ];

    system.stateVersion = lib.mkDefault stateVersion;

    # Владелец ставится ТУТ, а не на хосте: на хосте нет пользователя `owner`,
    # а внутри контейнера он есть. Без -R: подкаталоги создаёт сам сервис.
    system.activationScripts.containerStateDirs =
      lib.mkIf (stateDirs != [ ])
        (lib.concatMapStrings (dir: ''
          if [ -d ${lib.escapeShellArg dir} ]; then
            chown ${owner}:${owner} ${lib.escapeShellArg dir}
            chmod 0750 ${lib.escapeShellArg dir}
          fi
        '') stateDirs);
  };
in
{
  # --- для репозитория контейнера -------------------------------------------
  extra = {
    containers.${name} = {
      extra = {
        addressPrefix = addressPrefix;
        enableWAN = true;
        firewallAllowHost = true;
      };
      bindMounts = binds;
      config = containerModule;
    };
  };

  # --- для конфига хоста ----------------------------------------------------
  host = { lib, ... }: {
    # Создать каталоги до старта контейнеров. Существующие не трогаются,
    # поэтому с chown внутри контейнера не конфликтует.
    systemd.services.container-dirs = {
      description = "Create state directories for containers";
      wantedBy = [ "multi-user.target" ];
      # Глобы NixOS не пропускает (валидирует имя юнита), поэтому каждый модуль
      # добавляет свой контейнер — списки сливаются.
      before = [ "container@${name}.service" ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = lib.mkAfter (
        lib.concatMapStrings (dir: ''
          [ -d ${lib.escapeShellArg dir} ] || install -d -m 0755 -o root -g root ${lib.escapeShellArg dir}
        '') dirsToCreate
      );
    };
  } // lib.optionalAttrs (httpPort != null) {
    easynginx.${zone}.${name} = "http://${containerIp}:${toString httpPort}";
  };
}
