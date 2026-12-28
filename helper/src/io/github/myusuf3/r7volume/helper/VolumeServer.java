package io.github.myusuf3.r7volume.helper;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.net.SocketTimeoutException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;
import java.util.ArrayDeque;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/**
 * Line protocol. Both sides prove they know the key, and every message is tied to one connection and position:
 * <pre>
 * server: R7VOL1 serverNonce
 * client: mac clientNonce seq command      mac over "C serverNonce clientNonce seq command"
 * server: mac ok level max                 mac over "S serverNonce clientNonce seq ok level max"
 * </pre>
 * Commands are "get", "adj n" and "mute", and seq increases with every request. A wrong mac is answered with
 * "denied"; anything invalid closes the connection.
 */
final class VolumeServer {
    interface Volume {
        int level();
        int max();
        void adjust(int direction);
        void toggleMute();
    }

    private static final int MAX_LINE = 200;
    private static final int MAX_STEPS = 10;
    private static final int LOGIN_TIMEOUT_MS = 5_000;

    private final byte[] key;
    private final Volume volume;
    private final ServerSocket socket = new ServerSocket();
    private final Clients strangers = new Clients(8);
    private final Clients paired = new Clients(4);

    /** Open connections. A new one replaces the oldest when full, so idle connections cannot lock anyone out. */
    private static final class Clients {
        private final int limit;
        private final ArrayDeque<Socket> open = new ArrayDeque<>();
        private boolean closed;

        Clients(int limit) {
            this.limit = limit;
        }

        synchronized void add(Socket client) {
            if (closed) {
                close(client);
                return;
            }
            if (open.size() == limit) close(open.removeFirst());
            open.addLast(client);
        }

        synchronized void remove(Socket client) {
            open.remove(client);
        }

        synchronized void closeAll() {
            closed = true;
            for (Socket client : open) close(client);
            open.clear();
        }

        private static void close(Socket client) {
            try {
                client.close();
            } catch (IOException ignored) {
            }
        }
    }

    VolumeServer(int port, byte[] key, Volume volume) throws IOException {
        this.key = key;
        this.volume = volume;
        socket.setReuseAddress(true);
        socket.bind(new InetSocketAddress(port));
    }

    int port() {
        return socket.getLocalPort();
    }

    void start() {
        Thread t = new Thread(this::acceptAll, "r7volume-accept");
        t.setDaemon(true);
        t.start();
    }

    void stop() {
        try {
            socket.close();
        } catch (IOException ignored) {
        }
        strangers.closeAll();
        paired.closeAll();
    }

    private void acceptAll() {
        while (!socket.isClosed()) {
            try {
                Socket client = socket.accept();
                strangers.add(client);
                Thread t = new Thread(() -> {
                    try (Socket c = client) {
                        serve(c);
                    } catch (IOException | GeneralSecurityException | IllegalArgumentException ignored) {
                        // The client went away or sent something invalid; closing is the whole response.
                    } finally {
                        strangers.remove(client);
                        paired.remove(client);
                    }
                }, "r7volume-client");
                t.setDaemon(true);
                t.start();
            } catch (IOException e) {
                if (!socket.isClosed()) pause();
            }
        }
    }

    private static void pause() {
        try {
            Thread.sleep(200);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    private void serve(Socket client) throws IOException, GeneralSecurityException {
        client.setTcpNoDelay(true);
        client.setKeepAlive(true);
        byte[] random = new byte[16];
        new SecureRandom().nextBytes(random);
        String serverNonce = hex(random);
        InputStream in = client.getInputStream();
        OutputStream out = client.getOutputStream();
        send(out, "R7VOL1 " + serverNonce);
        long last = -1;
        boolean known = false;
        long loginDeadline = System.nanoTime() + LOGIN_TIMEOUT_MS * 1_000_000L;
        String line;
        while ((line = readLine(client, in, known ? 0 : loginDeadline)) != null) {
            String[] parts = line.split(" ", 4);
            if (parts.length != 4) return;
            String request = serverNonce + " " + parts[1] + " " + parts[2];
            String expected = mac("C " + request + " " + parts[3]);
            if (!MessageDigest.isEqual(expected.getBytes(StandardCharsets.US_ASCII), parts[0].getBytes(StandardCharsets.US_ASCII))) {
                send(out, "denied");
                return;
            }
            long seq = Long.parseLong(parts[2]);
            if (seq <= last) return;
            last = seq;
            if (!known) {
                known = true;
                client.setSoTimeout(0);
                strangers.remove(client);
                paired.add(client);
            }
            String reply = run(parts[3]);
            send(out, mac("S " + request + " " + reply) + " " + reply);
        }
    }

    private synchronized String run(String command) {
        if (command.equals("mute")) {
            volume.toggleMute();
        } else if (command.startsWith("adj ")) {
            int n = Integer.parseInt(command.substring(4));
            if (n < -MAX_STEPS || n > MAX_STEPS) throw new IllegalArgumentException("step");
            for (int i = 0; i < Math.abs(n); i++) volume.adjust(n > 0 ? 1 : -1);
        } else if (!command.equals("get")) {
            throw new IllegalArgumentException("command");
        }
        return "ok " + volume.level() + " " + volume.max();
    }

    private String mac(String message) throws GeneralSecurityException {
        Mac mac = Mac.getInstance("HmacSHA256");
        mac.init(new SecretKeySpec(key, "HmacSHA256"));
        return hex(mac.doFinal(message.getBytes(StandardCharsets.UTF_8)));
    }

    private static void send(OutputStream out, String line) throws IOException {
        out.write((line + "\n").getBytes(StandardCharsets.US_ASCII));
        out.flush();
    }

    /** Reads one line. A nonzero deadline covers the whole line, however slowly it arrives. */
    private static String readLine(Socket client, InputStream in, long deadline) throws IOException {
        StringBuilder line = new StringBuilder();
        while (true) {
            if (deadline != 0) {
                long left = (deadline - System.nanoTime()) / 1_000_000;
                if (left <= 0) throw new SocketTimeoutException();
                client.setSoTimeout((int) left);
            }
            int c = in.read();
            if (c == -1) return null;
            if (c == '\n') return line.toString();
            if (line.length() == MAX_LINE) throw new IOException("line too long");
            line.append((char) c);
        }
    }

    private static String hex(byte[] bytes) {
        StringBuilder s = new StringBuilder();
        for (byte b : bytes) s.append(Character.forDigit((b >> 4) & 15, 16)).append(Character.forDigit(b & 15, 16));
        return s.toString();
    }
}
