require "../../spec_helper"

private CONFIG = <<-YAML
  builds:
    - id: toy
      target: toy
      flags: [--release]
      platforms:
        - os: linux
          arch: arm64
          strategy: cross
          static: true
      cross:
        linker: zig
        sysroot: /opt/sysroots/{{ .Os }}-{{ .Arch }}
        link_flags: [-s]
  YAML

describe Crystalreleaser::Builders::Cross do
  # crystal only adds the object extension to a -o path that has none
  # (observed with 1.20.3: `-o out/foo.bar` writes the object to
  # out/foo.bar, `-o out/foo.bar.o` to out/foo.bar.o): it is given the path
  # of the object itself, which it keeps as it is.
  it "compiles to the object file the link reads, for a binary name with a dot as well" do
    Fixture.project(config: CONFIG.sub("target: toy\n", "target: toy\n    binary: foo.bar\n")) do |project|
      ctx = spec_context(project)
      build = ctx.config.builds.first
      cross = Crystalreleaser::Builders::Cross.new(ctx.host)
      dir = File.join(project.dir, "dist", "toy_linux_arm64")
      cross.compile_command(build, build.platforms.first, ctx).should eq([
        "crystal", "build", "src/toy.cr", "--cross-compile", "--target", "aarch64-linux-musl",
        "-o", File.join(dir, "foo.bar.o"), "--release", "--static",
      ])
      cross.link_command(build, build.platforms.first, ctx, [] of String)[4, 3]
        .should eq([File.join(dir, "foo.bar.o"), "-o", File.join(dir, "foo.bar")])
    end
  end

  # A windows object is <name>.obj, the .exe being what the link produces.
  it "compiles a windows object file to <name>.obj and links it into <name>.exe" do
    config = CONFIG.sub("os: linux", "os: windows").sub("        static: true\n", "").sub("target: toy\n", "target: toy\n    binary: foo.bar\n")
    Fixture.project(config: config) do |project|
      ctx = spec_context(project)
      build = ctx.config.builds.first
      cross = Crystalreleaser::Builders::Cross.new(ctx.host)
      dir = File.join(project.dir, "dist", "toy_windows_arm64")
      cross.compile_command(build, build.platforms.first, ctx).should eq([
        "crystal", "build", "src/toy.cr", "--cross-compile", "--target", "aarch64-windows-gnu",
        "-o", File.join(dir, "foo.bar.obj"), "--release",
      ])
      cross.link_command(build, build.platforms.first, ctx, [] of String)[4, 3]
        .should eq([File.join(dir, "foo.bar.obj"), "-o", File.join(dir, "foo.bar.exe")])
    end
  end

  # crystal keeps one cache folder per main file, whatever the target, and
  # writes the object there before moving it: two platforms of one build
  # compiled at the same time took each other's object (observed with
  # 1.20.3: the arm64 object moved into the amd64 folder, "machine type
  # arm64 conflicts with x64"). Each platform compiles in a cache of its own,
  # outside crystal's: crystal keeps the 10 latest folders of its cache and
  # deletes the others (CacheDir#cleanup), so a folder of ours there would go
  # with the next build of any other project.
  it "gives each platform a crystal cache of its own, outside crystal's" do
    config = CONFIG.sub("- os: linux\n", "- os: linux\n        arch: amd64\n        strategy: cross\n      - os: linux\n")
    Fixture.project(config: config) do |project|
      ctx = spec_context(project, env: {"HOME" => "/home/me"})
      build = ctx.config.builds.first
      cross = Crystalreleaser::Builders::Cross.new(ctx.host)
      build.platforms.map { |platform| cross.compile_env(build, platform, ctx)["CRYSTAL_CACHE_DIR"] }.should eq([
        "/home/me/.cache/crystalreleaser/crystal/toy_linux_amd64",
        "/home/me/.cache/crystalreleaser/crystal/toy_linux_arm64",
      ])

      ctx = spec_context(project, env: {"HOME" => "/home/me", "XDG_CACHE_HOME" => "/xdg", "CRYSTAL_CACHE_DIR" => "/cc"})
      cross.compile_env(build, build.platforms.first, ctx)["CRYSTAL_CACHE_DIR"].should eq("/xdg/crystalreleaser/crystal/toy_linux_amd64")
    end
  end

  # crystal picks the bindings of a C library from the version pkg-config
  # gives (OpenSSL above all), and pkg-config answers for the build machine:
  # a binary was compiled for the host's OpenSSL and linked to the sysroot's
  # (observed: 4.1.0 declared from Homebrew, 3.5.10 linked from Alpine). The
  # .pc files of the sysroot are searched first; a library the sysroot does
  # not describe is still answered by the host, as before.
  it "has pkg-config read the sysroot's .pc files first, then what it read before" do
    Fixture.project(config: CONFIG) do |project|
      sysroot = project.path("sysroot")
      config = CONFIG.sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot)
      project.write(".crystalreleaser.yml", config)
      project.write("sysroot/usr/lib/pkgconfig/libcrypto.pc", "Version: 3.5.10\n")
      project.write("sysroot/lib/pkgconfig/zlib.pc", "Version: 1.4\n")
      cross = Crystalreleaser::Builders::Cross.new(Crystalreleaser::Host.new("linux", "amd64", musl: false))

      ctx = spec_context(project, env: {"HOME" => "/home/me"})
      build = ctx.config.builds.first
      cross.compile_env(build, build.platforms.first, ctx)["PKG_CONFIG_PATH"]
        .should eq("#{sysroot}/lib/pkgconfig:#{sysroot}/usr/lib/pkgconfig")

      ctx = spec_context(project, env: {"HOME" => "/home/me", "PKG_CONFIG_PATH" => "/opt/homebrew/opt/openssl@4/lib/pkgconfig"})
      cross.compile_env(build, build.platforms.first, ctx)["PKG_CONFIG_PATH"]
        .should eq("#{sysroot}/lib/pkgconfig:#{sysroot}/usr/lib/pkgconfig:/opt/homebrew/opt/openssl@4/lib/pkgconfig")
    end
  end

  # FreeBSD keeps its .pc files under libdata, Debian and Ubuntu under the
  # target's own folder, Fedora under lib64.
  it "finds the .pc files where FreeBSD, Debian and Fedora keep them" do
    Fixture.project(config: CONFIG) do |project|
      sysroot = project.path("sysroot")
      project.write(".crystalreleaser.yml", CONFIG.sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot).sub("static: true", "static: false"))
      %w[usr/libdata/pkgconfig usr/local/libdata/pkgconfig usr/lib/aarch64-linux-gnu/pkgconfig usr/lib64/pkgconfig].each do |dir|
        project.write("sysroot/#{dir}/libcrypto.pc", "Version: 3.5.10\n")
      end
      # Another target's folder is not this build's.
      project.write("sysroot/usr/lib/x86_64-linux-gnu/pkgconfig/libcrypto.pc", "Version: 3.5.10\n")
      ctx = spec_context(project, env: {"HOME" => "/home/me"})
      build = ctx.config.builds.first
      Crystalreleaser::Builders::Cross.new(ctx.host).compile_env(build, build.platforms.first, ctx)["PKG_CONFIG_PATH"].should eq([
        "#{sysroot}/usr/lib/aarch64-linux-gnu/pkgconfig", "#{sysroot}/usr/lib64/pkgconfig",
        "#{sysroot}/usr/libdata/pkgconfig", "#{sysroot}/usr/local/libdata/pkgconfig",
      ].join(':'))
    end
  end

  # What the configuration asks for wins: its PKG_CONFIG_PATH stays ahead of
  # the sysroot, and only the inherited one goes behind.
  it "keeps a PKG_CONFIG_PATH of the configuration ahead of the sysroot" do
    Fixture.project(config: CONFIG) do |project|
      sysroot = project.path("sysroot")
      config = CONFIG.sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot)
        .sub("flags: [--release]", "flags: [--release]\n    env:\n      - PKG_CONFIG_PATH=/opt/custom/lib/pkgconfig")
      project.write(".crystalreleaser.yml", config)
      project.write("sysroot/usr/lib/pkgconfig/libcrypto.pc", "Version: 3.5.10\n")
      ctx = spec_context(project, env: {"HOME" => "/home/me", "PKG_CONFIG_PATH" => "/host"})
      build = ctx.config.builds.first
      Crystalreleaser::Builders::Cross.new(ctx.host).compile_env(build, build.platforms.first, ctx)["PKG_CONFIG_PATH"]
        .should eq("/opt/custom/lib/pkgconfig:#{sysroot}/usr/lib/pkgconfig")
    end
  end

  it "skips a pkgconfig folder it cannot list, as linking only needs the libraries" do
    Fixture.project(config: CONFIG) do |project|
      sysroot = project.path("sysroot")
      project.write(".crystalreleaser.yml", CONFIG.sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot))
      project.write("sysroot/usr/lib/pkgconfig/libcrypto.pc", "Version: 3.5.10\n")
      project.write("sysroot/lib/pkgconfig/zlib.pc", "Version: 1.4\n")
      File.chmod(project.path("sysroot/lib/pkgconfig"), 0o000)
      begin
        ctx = spec_context(project, env: {"HOME" => "/home/me"})
        build = ctx.config.builds.first
        Crystalreleaser::Builders::Cross.new(ctx.host).compile_env(build, build.platforms.first, ctx)["PKG_CONFIG_PATH"]
          .should eq("#{sysroot}/usr/lib/pkgconfig")
      ensure
        File.chmod(project.path("sysroot/lib/pkgconfig"), 0o755)
      end
    end
  end

  it "leaves pkg-config alone when the sysroot has no .pc file" do
    Fixture.project(config: CONFIG) do |project|
      sysroot = project.path("sysroot")
      project.write(".crystalreleaser.yml", CONFIG.sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot))
      project.write("sysroot/usr/lib/libgc.a", "")
      project.write("sysroot/lib/pkgconfig/.keep", "")
      cross = Crystalreleaser::Builders::Cross.new(Crystalreleaser::Host.new("linux", "amd64", musl: false))

      ctx = spec_context(project, env: {"HOME" => "/home/me"})
      build = ctx.config.builds.first
      cross.compile_env(build, build.platforms.first, ctx).has_key?("PKG_CONFIG_PATH").should be_false

      ctx = spec_context(project, env: {"HOME" => "/home/me", "PKG_CONFIG_PATH" => "/host"})
      cross.compile_env(build, build.platforms.first, ctx)["PKG_CONFIG_PATH"].should eq("/host")
    end
  end

  it "extracts the libraries of the link command crystal prints" do
    output = <<-TEXT
      Using compiled compiler at .build/crystal
      cc '/tmp/out/toy.o' -o '/tmp/out/toy'  -rdynamic -static -L/usr/local/lib -lpcre2-8 -lgc -lpthread -ldl -L/opt/x
      TEXT
    Crystalreleaser::Builders::Cross.link_flags(output).should eq(["-L/usr/local/lib", "-lpcre2-8", "-lgc", "-lpthread", "-ldl", "-L/opt/x"])
  end

  # The line Crystal 1.20.3 prints on macOS for a program that requires
  # OpenSSL: a library found through pkg-config comes as a shell command
  # substitution, with what to link when pkg-config is missing. That fallback
  # is the only part that does not describe the build machine.
  it "takes the fallback of the libraries crystal looks up with pkg-config" do
    output = "cc xd120.o -o xd120  -rdynamic -L/opt/crystal/embedded/lib -lz " \
             "`command -v pkg-config > /dev/null && pkg-config --libs --silence-errors libssl || printf %s '-lssl -lcrypto'` " \
             "`command -v pkg-config > /dev/null && pkg-config --libs --silence-errors libcrypto || printf %s '-lcrypto'` " \
             "-L/opt/homebrew/Cellar/bdw-gc/8.2.12/lib -lgc -liconv\n"
    Crystalreleaser::Builders::Cross.link_flags(output).should eq([
      "-L/opt/crystal/embedded/lib", "-lz", "-lssl", "-lcrypto", "-L/opt/homebrew/Cellar/bdw-gc/8.2.12/lib", "-lgc", "-liconv",
    ])
  end

  # The line Crystal 1.20.3 prints for aarch64-windows-gnu: the entry
  # point is wmain (-municode) and the main stack is 8 MiB (--stack), both
  # needed by the program, not only by the machine that built it.
  it "keeps the entry point and stack size of a windows link command" do
    output = "cc hello.obj -o hello  -Wl,--stack,0x800000 -L/opt/crystal/embedded/lib -L/opt/homebrew/lib -lgc " \
             "-municode -lntdll -liconv -ladvapi32 -lshell32 -lole32 -lws2_32 -lkernel32\n"
    Crystalreleaser::Builders::Cross.link_flags(output).should eq([
      "-Wl,--stack,0x800000", "-L/opt/crystal/embedded/lib", "-L/opt/homebrew/lib", "-lgc", "-municode",
      "-lntdll", "-liconv", "-ladvapi32", "-lshell32", "-lole32", "-lws2_32", "-lkernel32",
    ])
  end

  it "refuses a command substitution it cannot read rather than passing pieces of it to the linker" do
    expect_raises(Crystalreleaser::BuildError, "cannot read the libraries of `llvm-config --libs` in the link command") do
      Crystalreleaser::Builders::Cross.link_flags("cc toy.o -o toy -lgc `llvm-config --libs`\n")
    end
  end

  it "fails when the compiler printed no link command, instead of linking without any library" do
    expect_raises(Crystalreleaser::BuildError, "no link command in the output of crystal build --cross-compile:\nUsing compiled compiler") do
      Crystalreleaser::Builders::Cross.link_flags("Using compiled compiler\n")
    end
  end

  # zig prefixes even absolute -L paths with --sysroot (observed with zig
  # 0.17.1: "unable to open library directory <sysroot><sysroot>/lib"), so
  # with zig the sysroot is only given through absolute -L paths. And unlike
  # gcc, which adds libgcc_eh implicitly, zig cc needs -lunwind for the
  # _Unwind_* symbols of Crystal's exception handling on linux.
  it "links with zig against the sysroot's library folders, with libunwind, the libraries and the extra flags" do
    Fixture.project(config: CONFIG) do |project|
      ctx = spec_context(project)
      build = ctx.config.builds.first
      out = File.join(project.dir, "dist", "toy_linux_arm64", "toy")
      Crystalreleaser::Builders::Cross.new(ctx.host)
        .link_command(build, build.platforms.first, ctx, ["-L/usr/local/lib", "-lgc", "-lpcre2-8"]).should eq([
        "zig", "cc", "-target", "aarch64-linux-musl",
        "#{out}.o", "-o", out, "-static",
        "-L/opt/sysroots/linux-arm64/lib", "-L/opt/sysroots/linux-arm64/usr/lib", "-L/opt/sysroots/linux-arm64/usr/local/lib",
        "-lgc", "-lpcre2-8", "-lunwind", "-s",
      ])
    end
  end

  # zig cc needs -lunwind on windows too (observed with zig 0.17.1: the
  # _Unwind_* symbols are undefined without it), and it prefers a library's
  # .a over its .dll.a: a sysroot holding both still gives a binary that
  # loads no DLL but Windows' own.
  it "links a windows .exe with zig, keeping the entry point and the stack size" do
    config = CONFIG.sub("os: linux", "os: windows").sub("        static: true\n", "")
    Fixture.project(config: config) do |project|
      ctx = spec_context(project)
      build = ctx.config.builds.first
      dir = File.join(project.dir, "dist", "toy_windows_arm64")
      Crystalreleaser::Builders::Cross.new(ctx.host)
        .link_command(build, build.platforms.first, ctx, ["-Wl,--stack,0x800000", "-L/opt/x", "-lgc", "-municode", "-lntdll"])
        .should eq([
          "zig", "cc", "-target", "aarch64-windows-gnu",
          File.join(dir, "toy.obj"), "-o", File.join(dir, "toy.exe"),
          "-L/opt/sysroots/windows-arm64/lib", "-L/opt/sysroots/windows-arm64/usr/lib", "-L/opt/sysroots/windows-arm64/usr/local/lib",
          "-Wl,--stack,0x800000", "-lgc", "-municode", "-lntdll", "-lunwind", "-s",
        ])
    end
  end

  it "links with cc and an explicit target when cc is clang" do
    Fixture.project(config: CONFIG.sub("linker: zig", "linker: cc")) do |project|
      ctx = spec_context(project)
      build = ctx.config.builds.first
      Crystalreleaser::Builders::Cross.new(ctx.host)
        .link_command(build, build.platforms.first, ctx, [] of String, cc_version: "Apple clang version 17.0.0 (clang-1700.6.3.2)\n")
        .first(4).should eq(["cc", "--target=aarch64-linux-musl", "--sysroot", "/opt/sysroots/linux-arm64"])
    end
  end

  # gcc has no --target: it only links for the target it was built for
  # ("unrecognized command-line option '--target=...'", gcc 15.2.0), and a
  # cross gcc is installed under the name of its target.
  it "links with the cross gcc of the target when cc is gcc" do
    Fixture.project(config: CONFIG.sub("linker: zig", "linker: cc")) do |project|
      ctx = spec_context(project)
      build = ctx.config.builds.first
      Crystalreleaser::Builders::Cross.new(ctx.host)
        .link_command(build, build.platforms.first, ctx, [] of String, cc_version: "cc (Alpine 15.2.0) 15.2.0\n")
        .first(3).should eq(["aarch64-linux-musl-gcc", "--sysroot", "/opt/sysroots/linux-arm64"])
    end
  end

  it "fails cleanly without the sysroot" do
    Fixture.project(config: CONFIG.sub("/opt/sysroots", "/nonexistent/sysroots")) do |project|
      ctx = spec_context(project)
      build = ctx.config.builds.first
      expect_raises(Crystalreleaser::BuildError,
        "toy linux/arm64: sysroot not found: /nonexistent/sysroots/linux-arm64 (it must hold the target's " \
        "static libraries; crystalreleaser does not provide it)") do
        Crystalreleaser::Builders::Cross.new(ctx.host).build(build, build.platforms.first, ctx)
      end
    end
  end

  it "cross-compiles for real with the sysroot in CRYSTALRELEASER_SYSROOT", tags: "cross" do
    sysroot = ENV["CRYSTALRELEASER_SYSROOT"]? || fail("set CRYSTALRELEASER_SYSROOT to a linux-arm64 musl sysroot")
    Fixture.project(config: CONFIG.sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot).sub("[--release]", "[]")) do |project|
      ctx = spec_context(project, Crystalreleaser::Host.current, env: ENV.to_h)
      build = ctx.config.builds.first
      path = Crystalreleaser::Builders::Cross.new(ctx.host).build(build, build.platforms.first, ctx)
      description = Crystalreleaser::Builders.describe(path.to_s).should_not be_nil
      Crystalreleaser::Builders.file_warnings(description, "linux", "arm64", static: true).should be_empty
    end
  end

  # The build machine is made to announce an OpenSSL no sysroot has: the
  # binary must be compiled for the version the sysroot's own libcrypto.pc
  # gives, which is the library it is linked to.
  it "compiles for the sysroot's OpenSSL, not the build machine's", tags: "cross" do
    sysroot = ENV["CRYSTALRELEASER_SYSROOT"]? || fail("set CRYSTALRELEASER_SYSROOT to a linux-arm64 musl sysroot")
    pc = Crystalreleaser::Builders::Cross.pkg_config_locations("aarch64-linux-musl")
      .map { |dir| File.join(sysroot, dir, "libcrypto.pc") }.find { |file| File.exists?(file) } ||
         fail("no libcrypto.pc in #{sysroot}")
    version = File.read_lines(pc).find!(&.starts_with?("Version:")).lchop("Version:").strip
    Fixture.project(config: CONFIG.sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot).sub("[--release]", "[]")) do |project|
      project.write("src/toy.cr", "require \"openssl\"\nputs \"openssl-bindings=\#{LibCrypto::OPENSSL_VERSION}\"\n")
      %w[libcrypto libssl].each do |name|
        project.write("host-pc/#{name}.pc", "Name: #{name}\nDescription: the build machine's\nVersion: 3.0.0\nLibs: -l#{name.lchop("lib")}\n")
      end
      env = ENV.to_h.merge({"PKG_CONFIG_PATH" => project.path("host-pc")})
      ctx = spec_context(project, Crystalreleaser::Host.current, env: env)
      build = ctx.config.builds.first
      path = Crystalreleaser::Builders::Cross.new(ctx.host).build(build, build.platforms.first, ctx)
      # Read as bytes: a binary is no UTF-8 text for a regex to scan.
      binary = File.read(path)
      mark = "openssl-bindings="
      start = binary.byte_index(mark) || fail("#{mark} is not in the binary")
      compiled_for = binary.to_slice[start + mark.bytesize, 16].take_while { |byte| byte.chr.ascii_number? || byte.chr == '.' }
      String.new(Slice.new(compiled_for.to_unsafe, compiled_for.size)).should eq(version)
    end
  end

  it "cross-compiles a windows .exe with the sysroot in CRYSTALRELEASER_WINDOWS_SYSROOT", tags: "cross-windows" do
    sysroot = ENV["CRYSTALRELEASER_WINDOWS_SYSROOT"]? ||
              fail("set CRYSTALRELEASER_WINDOWS_SYSROOT to the lib/ parent of an MSYS2 clangarm64 tree")
    config = CONFIG.sub("os: linux", "os: windows").sub("        static: true\n", "")
      .sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot).sub("[--release]", "[]")
    Fixture.project(config: config) do |project|
      project.write("src/toy.cr", "begin\n  raise \"boom\"\nrescue ex\n  puts ex.message\nend\n")
      ctx = spec_context(project, Crystalreleaser::Host.current, env: ENV.to_h)
      build = ctx.config.builds.first
      path = Crystalreleaser::Builders::Cross.new(ctx.host).build(build, build.platforms.first, ctx)
      File.basename(path).should eq("toy.exe")
      description = Crystalreleaser::Builders.describe(path.to_s).should_not be_nil
      description.should start_with("PE32+ executable")
      Crystalreleaser::Builders.file_warnings(description, "windows", "arm64", static: false).should be_empty
    end
  end

  # A program that requires OpenSSL makes crystal print the libraries it
  # looks up with pkg-config as shell command substitutions: the link line
  # this builder has to read for real, not the plain one of a toy.
  it "cross-compiles a program that links OpenSSL", tags: "cross" do
    sysroot = ENV["CRYSTALRELEASER_SYSROOT"]? || fail("set CRYSTALRELEASER_SYSROOT to a linux-arm64 musl sysroot")
    Fixture.project(config: CONFIG.sub("/opt/sysroots/{{ .Os }}-{{ .Arch }}", sysroot).sub("[--release]", "[]")) do |project|
      project.write("src/toy.cr", "require \"openssl\"\nputs OpenSSL::SSL::Context::Client.new.class\n")
      ctx = spec_context(project, Crystalreleaser::Host.current, env: ENV.to_h)
      build = ctx.config.builds.first
      path = Crystalreleaser::Builders::Cross.new(ctx.host).build(build, build.platforms.first, ctx)
      description = Crystalreleaser::Builders.describe(path.to_s).should_not be_nil
      Crystalreleaser::Builders.file_warnings(description, "linux", "arm64", static: true).should be_empty
    end
  end
end
