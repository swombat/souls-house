// Puts a component test inside the phone app the way an installed build is
// recognised before the server's native_app prop: the verified iOS ingress
// handler ($lib/phoneBridge isPhoneApp). Call leavePhoneApp in afterEach.
export function enterPhoneApp() {
  window.webkit = { messageHandlers: { housePhoneIngress: { postMessage: () => Promise.resolve() } } };
}

export function leavePhoneApp() {
  delete window.webkit;
}
