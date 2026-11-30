{
  lib,
  pkgs,
}: let
  match = props: {match._props = props;};
  ids = map (app-id: match {inherit app-id;});
  rule = matches: extra: {_children = matches ++ extra;};
  onWorkspace = appIds: workspace:
    rule (ids appIds) [
      {open-on-workspace = workspace;}
      {open-focused = true;}
    ];
  floatingBorder = [
    {open-floating = true;}
    {
      border = {
        on = {};
        width = 2;
      };
    }
    {shadow.on = {};}
  ];
  # Nectar Island is 400px wide on the 1920px output. Niri positions floating
  # windows relative to the work area, which starts below the 40px Noctalia
  # bar, so y=8 lands just under the bar.
  islandX = (1920 - 400) / 2;
  islandY = 8;
in {
  spawn-at-startup = [
    [(lib.getExe' pkgs.blueman "blueman-applet")]
    [(lib.getExe' pkgs.networkmanagerapplet "nm-applet") "--indicator"]
  ];

  output = [
    {
      _args = ["eDP-1"];
      scale = 1;
      transform = "normal";
      mode = "1920x1200@60.003";
    }
  ];

  workspace = [
    {_args = ["Work"];}
    {
      _args = ["Utilities"];
      layout = {
        gaps = 0;
      };
    }
    {
      _args = ["Entertainment"];
      layout = {
        gaps = 0;
        border.off = {};
        default-column-width.proportion = 1.0;
      };
    }
  ];

  window-rule = [
    {
      geometry-corner-radius = [12.0 12.0 12.0 12.0];
      clip-to-geometry = true;
    }
    {
      _children =
        [(match {is-window-cast-target = true;})]
        ++ [
          {
            border = {
              on = {};
              width = 5;
              active-color = "#d20f39";
            };
          }
          {focus-ring.off = {};}
          {
            shadow = {
              on = {};
              color = "#d20f3970";
            };
          }
        ];
    }
    (rule (ids [
      "zen"
      "yazi"
      "mpv"
      "imv"
      "kitty"
      "nchat"
      "nvim"
      "sioyek"
      "concord"
      "discord"
      "Discord"
      "^libreoffice-.*$"
    ]) [{open-maximized = true;}])
    (rule (ids [
        "thunar"
        "pavucontrol"
        "blueman-manager"
        "nm-connection-editor"
        "chromium"
        "btop"
      ])
      floatingBorder)
    (rule (ids [
      "kitty"
      "sioyek"
      "nvim"
    ]) [{default-column-display = "tabbed";}])
    (rule (ids [
        "kitty"
        "nchat"
        "nvim"
        "ferdium"
        "yazi"
      ]) [
        {
          background-effect = {
            blur = true;
            xray = false;
          };
        }
      ])
    (rule (ids ["discord" "Discord"]) [{scroll-factor = 0.4;}])
    {
      _children =
        [(match {app-id = "it.catboy.ripdrag";})]
        ++ [
          {open-floating = true;}
          {
            border = {
              active-color = "#a6e3a1";
              width = 2;
            };
          }
          {
            focus-ring = {
              active-color = "#a6e3a1";
              width = 5;
            };
          }
        ];
    }
    # Keep the pdfpc presenter console on the laptop while the presentation
    # window can be moved to the projector.
    (rule
      [
        (match {
          app-id = "pdfpc";
          title = "pdfpc - presenter";
        })
      ]
      [
        {open-on-output = "eDP-1";}
        {open-focused = true;}
      ])
    # Windowed pdfpc renders the audience view at the window size, so a tiled
    # presentation is rendered at half resolution. Fullscreen it on open.
    (rule
      [
        (match {
          app-id = "pdfpc";
          title = "pdfpc - presentation";
        })
      ]
      [
        {open-focused = false;}
        {open-fullscreen = true;}
      ])
    (onWorkspace ["sioyek" "nvim" "papyri" "com.t3tools.T3Code"] "Work")
    (onWorkspace ["zen" "yazi" "kitty"] "Utilities")
    (onWorkspace ["ferdium" "nchat" "discord" "Discord" "concord" "YouTube Music Desktop App"] "Entertainment")
    (rule
      [
        (match {app-id = "Ds9.tcl";})
        (match {app-id = "Toplevel";})
        (match {app-id = "pyraf";})
        (match {title = "PyRAF";})
      ]
      floatingBorder)
    (rule (ids ["yad"]) [
      {open-floating = true;}
      {open-focused = true;}
    ])
    (rule (ids ["dev.noctalia.Noctalia"]) [{open-floating = true;}])
    # NectarLink's Nectar Island overlay is a Qt.Tool window. On Wayland it is
    # titled "Nectar Island - PiP"; under XWayland it is "Nectar Island".
    # Keep it floating, unfocused and undecorated so Niri doesn't tile it.
    (rule
      [
        (match {title = "Nectar Island - PiP";})
        (match {title = "Nectar Island";})
      ]
      [
        {open-floating = true;}
        {open-focused = false;}
        {
          default-floating-position._props = {
            x = islandX;
            y = islandY;
          };
        }
        {border.off = {};}
        {shadow.off = {};}
      ])
  ];

  layer-rule = [
    {
      _children =
        [(match {namespace = "^noctalia-overview";})]
        ++ [{place-within-backdrop = true;}];
    }
    {
      _children =
        [
          (match {namespace = "vicinae";})
          (match {namespace = "noctalia-notification";})
        ]
        ++ [{block-out-from = "screencast";}];
    }
    {
      _children =
        [(match {namespace = "^noctalia-(bar-.+|notification|dock|panel|attached-panel|osd|window-switcher)$";})]
        ++ [
          {
            background-effect = {
              blur = true;
              xray = false;
            };
          }
        ];
    }
  ];
}
