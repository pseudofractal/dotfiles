{
  description = "{{slug}}";

  inputs.nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";

  outputs = {
    self,
    nixpkgs,
  }: let
    system = "x86_64-linux";
    pkgs = import nixpkgs {inherit system;};
  in {
    devShells.${system}.default = pkgs.mkShell {
      packages = with pkgs; [
        python312
        uv
      ];

      UV_PYTHON = "${pkgs.python312}/bin/python";
      UV_PYTHON_DOWNLOADS = "never";
    };

    formatter.${system} = pkgs.alejandra;
  };
}
