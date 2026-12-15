{ rustPlatform }:
rustPlatform.buildRustPackage {
  pname = "nono-approval-bridge";
  version = "0.1.0";

  src = ./.;

  cargoLock.lockFile = ./Cargo.lock;

  meta.mainProgram = "nono-approval-bridge";
}
