args:
rec {
  mkUixShell = (import ./mkUixShell.nix) args;

  # Контейнеры как отдельные флейки через extra-container.
  mkContainer = (import ./mkContainer.nix) args;

  # Устарело: собирает контейнер в конфиг хоста (nixosConfigurations + tmpfiles).
  # Оставлено для старых хостов, новое — mkContainer.
  mkWebContainer = (import ./mkWebContainer.nix) args;

  mkUixVscodeShell = (import ./mkUixVscodeShell.nix) ({ inherit mkUixShell; } // args);
}
