%global debug_package %{nil}

Name:           focus-editor
Version:        %{focus_version}
Release:        1%{?dist}
Summary:        Focus text editor
License:        %{focus_license}
URL:            https://focus-editor.dev/
Source0:        focus
Source1:        LICENSE
Source2:        THIRD-PARTY-NOTICES
Source3:        dev.focus-editor.focus.desktop
Source4:        focus.png
ExclusiveArch:  x86_64

# RPM detects ordinary ELF dependencies; SDL loads these libraries at runtime.
Requires:       libvulkan.so.1()(64bit)
Requires:       libX11.so.6()(64bit)
Requires:       libXext.so.6()(64bit)
Requires:       libwayland-client.so.0()(64bit)
Requires:       libwayland-cursor.so.0()(64bit)
Requires:       libwayland-egl.so.1()(64bit)
Requires:       libxkbcommon.so.0()(64bit)
Recommends:     mesa-vulkan-drivers
Recommends:     libdecor-0.so.0()(64bit)
Recommends:     libfontconfig.so.1()(64bit)
Recommends:     libXcursor.so.1()(64bit)
Recommends:     libXfixes.so.3()(64bit)
Recommends:     libXi.so.6()(64bit)
Recommends:     libXrandr.so.2()(64bit)
Recommends:     libXss.so.1()(64bit)
Recommends:     libXtst.so.6()(64bit)
Recommends:     xdg-utils

%description
A simple graphical code editor whose goal is to get out of your way.

%install
install -Dm755 "%{SOURCE0}" "%{buildroot}%{_bindir}/focus"
install -Dm644 "%{SOURCE1}" "%{buildroot}%{_licensedir}/%{name}/LICENSE"
install -Dm644 "%{SOURCE2}" "%{buildroot}%{_licensedir}/%{name}/THIRD-PARTY-NOTICES"
install -Dm644 "%{SOURCE3}" "%{buildroot}%{_datadir}/applications/dev.focus-editor.focus.desktop"
install -Dm644 "%{SOURCE4}" "%{buildroot}%{_datadir}/pixmaps/dev.focus-editor.focus.png"

%files
%{_bindir}/focus
%{_datadir}/applications/dev.focus-editor.focus.desktop
%{_datadir}/pixmaps/dev.focus-editor.focus.png
%dir %{_licensedir}/%{name}
%license %{_licensedir}/%{name}/LICENSE
%license %{_licensedir}/%{name}/THIRD-PARTY-NOTICES
