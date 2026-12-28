package parity_vault

import "core:strings"
import "core:testing"
import "../../../src/gostd"
import "../../../src/vault"

@(test)
TestDecryptBlobRejectsInvalidNonceLengths :: proc(t: ^testing.T) {
	key: [32]byte
	cipher: [16]byte
	raw_cipher, ce := gostd.base64_encode(cipher[:], A())
	if !testing.expect(t, ce == nil) do return
	defer delete(raw_cipher, A())
	for length in ([5]int{0, 1, 11, 13, 24}) {
		nonce: [24]byte
		n, ae := gostd.base64_encode(nonce[:length], A())
		if !testing.expect(t, ae == nil) do return
		defer delete(n, A())
		for aad in ([2]string{"", ",\"aad_b64\":\"Y29udGV4dA==\""}) {
			blob, be := strings.concatenate({"{\"nonce_b64\":\"", n, "\",\"ciphertext_b64\":\"", raw_cipher, "\"", aad, "}"}, A())
			if !testing.expect(t, be == nil) do return
			defer delete(blob, A())
			plain, err := vault.open_blob(key[:], blob, "context", A())
			delete(plain, A())
			expect_error(t, err, .Decrypt_Failed, "decrypt failed")
		}
	}
}
