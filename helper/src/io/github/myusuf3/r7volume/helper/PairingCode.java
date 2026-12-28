package io.github.myusuf3.r7volume.helper;

import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.security.SecureRandom;

/** The code shown on the R7 and typed into the Mac app. Both sides derive the shared key from it. */
final class PairingCode {
    /** 32 symbols without I, L, O and U, which are easy to misread. */
    private static final String SYMBOLS = "0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    /** 80 random bits, so recorded traffic cannot be used to guess the code. */
    private static final int LENGTH = 16;

    private PairingCode() { }

    static String generate() {
        SecureRandom random = new SecureRandom();
        StringBuilder code = new StringBuilder();
        for (int i = 0; i < LENGTH; i++) code.append(SYMBOLS.charAt(random.nextInt(SYMBOLS.length())));
        return code.toString();
    }

    static String forDisplay(String code) {
        return code.replaceAll("(.{4})(?!$)", "$1-");
    }

    static byte[] key(String code) {
        try {
            return MessageDigest.getInstance("SHA-256").digest(("R7VOL1 " + code).getBytes(StandardCharsets.US_ASCII));
        } catch (GeneralSecurityException e) {
            throw new IllegalStateException(e);
        }
    }
}
