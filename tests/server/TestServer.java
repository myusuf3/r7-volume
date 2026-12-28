package io.github.myusuf3.r7volume.helper;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;

/** Runs the helper's real server on this Mac with a volume kept in files. Prints its port; "s" on stdin stops the server; closing stdin exits. */
final class TestServer {
    public static void main(String[] args) throws Exception {
        Path dir = Path.of(args[0]);
        VolumeServer s = new VolumeServer(args.length > 2 ? Integer.parseInt(args[2]) : 0, PairingCode.key(args[1]), new VolumeServer.Volume() {
            int read(String f) {
                try {
                    return Integer.parseInt(Files.readString(dir.resolve(f)).trim());
                } catch (IOException e) {
                    throw new RuntimeException(e);
                }
            }
            void write(String f, int v) {
                try {
                    Files.writeString(dir.resolve(f), v + "\n");
                } catch (IOException e) {
                    throw new RuntimeException(e);
                }
            }
            void delay() {
                try {
                    if (Files.exists(dir.resolve("slow"))) Thread.sleep(30);
                    if (Files.deleteIfExists(dir.resolve("hang"))) Thread.sleep(6000);
                } catch (IOException | InterruptedException e) {
                    throw new RuntimeException(e);
                }
            }
            @Override public int level() { return read("vol"); }
            @Override public int max() { return read("max"); }
            @Override public void adjust(int d) { delay(); write("vol", Math.max(0, Math.min(max(), level() + d))); }
            @Override public void toggleMute() {
                if (level() == 0) { write("vol", read("unmuted")); } else { write("unmuted", level()); write("vol", 0); }
            }
        });
        s.start();
        System.out.println(s.port());
        int c;
        while ((c = System.in.read()) != -1) if (c == 's') s.stop();
    }
}
