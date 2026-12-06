function fromBase64(value) {
  const base64 = value.replace(/-/g, "+").replace(/_/g, "/");
  return Uint8Array.from(atob(base64), (character) => character.charCodeAt(0));
}

function toBase64(buffer) {
  const bytes = new Uint8Array(buffer);
  return btoa(Array.from(bytes, (byte) => String.fromCharCode(byte)).join(""))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/, "");
}

function decodeOptions(options) {
  options.challenge = fromBase64(options.challenge);
  if (options.user) options.user.id = fromBase64(options.user.id);

  for (const credential of options.excludeCredentials ?? []) {
    credential.id = fromBase64(credential.id);
  }

  return options;
}

function encodeCredential(credential) {
  const response = {};
  for (const key of ["clientDataJSON", "attestationObject", "authenticatorData", "signature", "userHandle"]) {
    if (credential.response[key]) response[key] = toBase64(credential.response[key]);
  }

  return { type: credential.type, rawId: toBase64(credential.rawId), response };
}

async function post(path, body, signal, fallback) {
  const csrf = document.querySelector("meta[name='csrf-token']")?.content;
  const response = await fetch(path, {
    method: "POST",
    credentials: "same-origin",
    signal,
    headers: { "Content-Type": "application/json", "X-CSRF-Token": csrf },
    body: JSON.stringify(body),
  });

  const result = await response.json().catch(() => null);
  if (!response.ok || !result) throw new Error(result?.error ?? fallback);
  return result;
}

function mountPasskey(element) {
  const abort = new AbortController();
  const { origin, mode, options, finish, error, unavailable } = element.dataset;
  const button = element.querySelector("button[type='submit']");
  const status = element.querySelector("[data-passkey-status]");

  async function enable() {
    if (window.location.origin !== origin || !window.isSecureContext || !window.PublicKeyCredential) {
      if (status && unavailable) status.textContent = unavailable;
      return;
    }

    if (!options) {
      element.hidden = false;
      return;
    }

    const supported = await PublicKeyCredential.isUserVerifyingPlatformAuthenticatorAvailable()
      .catch(() => false);
    if (abort.signal.aborted) return;

    if (!supported) {
      if (status && unavailable) status.textContent = unavailable;
      return;
    }

    element.hidden = false;
    button.disabled = false;
    element.addEventListener("submit", submit, { signal: abort.signal });
  }

  async function submit(event) {
    event.preventDefault();
    if (button.disabled) return;
    button.disabled = true;
    status.textContent = "";

    const password = element.querySelector("input[type='password']");

    try {
      const request = mode === "register"
        ? { name: element.elements["passkey[name]"].value, password: password.value }
        : {};
      if (password) password.value = "";

      const challenge = await post(options, request, abort.signal, error);
      const publicKey = decodeOptions(challenge.public_key);
      const method = mode === "register" ? "create" : "get";
      const credential = await navigator.credentials[method]({ publicKey, signal: abort.signal });
      if (!credential) return;

      const result = await post(finish, {
        request_id: challenge.request_id,
        credential: encodeCredential(credential),
      }, abort.signal, error);
      window.location.assign(result.redirect_to);
    } catch (reason) {
      if (!abort.signal.aborted) {
        status.textContent = reason.name === "Error" ? reason.message : error;
      }
    } finally {
      if (!abort.signal.aborted) button.disabled = false;
    }
  }

  void enable();
  return () => abort.abort();
}

export const Passkey = {
  mounted() { this.stopPasskey = mountPasskey(this.el); },
  destroyed() { this.stopPasskey(); },
};

document.addEventListener("DOMContentLoaded", () => {
  document.querySelectorAll("[data-passkey-static]").forEach(mountPasskey);
});
