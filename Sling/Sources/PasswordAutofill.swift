import Foundation

struct CapturedLogin: Decodable, Identifiable, Sendable {
    let username: String
    let password: String
    let host: String
    let url: String
    let title: String

    var id: String { url + "|" + username }
}

enum PasswordAutofillScript {
    static let source = #"""
    (function () {
      if (window.__slingPasswordBridge) { return; }
      window.__slingPasswordBridge = true;

      function isVisible(element) {
        if (!element || element.disabled || element.readOnly) { return false; }
        var rect = element.getBoundingClientRect();
        var style = window.getComputedStyle(element);
        return rect.width > 0 && rect.height > 0 && style.visibility !== 'hidden' && style.display !== 'none';
      }

      function passwordFields() {
        return Array.prototype.slice.call(document.querySelectorAll('input[type="password"]')).filter(isVisible);
      }

      function visibleInputs() {
        return Array.prototype.slice.call(document.querySelectorAll('input')).filter(isVisible);
      }

      function usernameOnlyField() {
        var inputs = visibleInputs();
        var autocompleteMatch = inputs.filter(function (input) {
          var autocomplete = (input.getAttribute('autocomplete') || '').toLowerCase();
          return autocomplete.indexOf('username') >= 0 || autocomplete.indexOf('email') >= 0;
        })[0];
        if (autocompleteMatch) { return autocompleteMatch; }
        return inputs.filter(function (input) {
          var type = (input.getAttribute('type') || 'text').toLowerCase();
          return type === 'email';
        })[0] || null;
      }

      function usernameField(passwordField) {
        var form = passwordField.form || document;
        var inputs = Array.prototype.slice.call(form.querySelectorAll('input')).filter(isVisible);
        var autocompleteMatch = inputs.filter(function (input) {
          var autocomplete = (input.getAttribute('autocomplete') || '').toLowerCase();
          return autocomplete.indexOf('username') >= 0 || autocomplete.indexOf('email') >= 0;
        })[0];
        if (autocompleteMatch) { return autocompleteMatch; }
        var passwordIndex = inputs.indexOf(passwordField);
        for (var index = passwordIndex - 1; index >= 0; index -= 1) {
          var candidate = inputs[index];
          var type = (candidate.getAttribute('type') || 'text').toLowerCase();
          if (type === 'text' || type === 'email' || type === 'tel' || type === 'number') { return candidate; }
        }
        return inputs.filter(function (input) {
          var type = (input.getAttribute('type') || 'text').toLowerCase();
          return type === 'text' || type === 'email' || type === 'tel';
        })[0] || null;
      }

      function setValue(element, value) {
        if (!element) { return; }
        var prototype = element instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : HTMLInputElement.prototype;
        var descriptor = Object.getOwnPropertyDescriptor(prototype, 'value');
        if (descriptor && descriptor.set) { descriptor.set.call(element, value); } else { element.value = value; }
        element.dispatchEvent(new Event('input', { bubbles: true }));
        element.dispatchEvent(new Event('change', { bubbles: true }));
        element.dispatchEvent(new KeyboardEvent('keyup', { bubbles: true, key: 'Unidentified' }));
      }

      function post(name, payload) {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers[name]) {
            window.webkit.messageHandlers[name].postMessage(payload);
          }
        } catch (error) { }
      }

      window.__slingHasLoginForm = function () { return passwordFields().length > 0; };

      window.__slingFill = function (username, password) {
        var passwordField = passwordFields()[0];
        if (!passwordField) {
          var usernameOnly = usernameOnlyField();
          if (usernameOnly && username) {
            setValue(usernameOnly, username);
            usernameOnly.focus();
            return true;
          }
          return false;
        }
        var userField = usernameField(passwordField);
        if (userField && username) { setValue(userField, username); }
        setValue(passwordField, password);
        passwordField.focus();
        return true;
      };

      window.__slingCapture = function () {
        var passwordField = passwordFields()[0];
        if (!passwordField || !passwordField.value) { return null; }
        var userField = usernameField(passwordField);
        return {
          username: userField ? userField.value : '',
          password: passwordField.value,
          host: window.location.hostname,
          url: window.location.href,
          title: document.title || window.location.hostname
        };
      };

      var lastFocusAt = 0;
      document.addEventListener('focusin', function (event) {
        var target = event.target;
        if (!target || target.tagName !== 'INPUT') { return; }
        var type = (target.getAttribute('type') || '').toLowerCase();
        if (type !== 'password' && type !== 'email' && type !== 'text') { return; }
        var autocomplete = (target.getAttribute('autocomplete') || '').toLowerCase();
        var looksLikeLogin = type === 'password' || autocomplete.indexOf('username') >= 0 || autocomplete.indexOf('email') >= 0;
        if (!looksLikeLogin) {
          var form = target.form;
          if (!form || !form.querySelector('input[type="password"]')) { return; }
        }
        var now = Date.now();
        if (now - lastFocusAt < 500) { return; }
        lastFocusAt = now;
        post('slingLoginFocus', { host: window.location.hostname, url: window.location.href });
      }, true);

      function submitCapture() {
        window.setTimeout(function () {
          var capture = window.__slingCapture();
          if (capture) { post('slingLoginSubmit', capture); }
        }, 450);
      }

      document.addEventListener('submit', submitCapture, true);
      document.addEventListener('click', function (event) {
        var target = event.target;
        if (!target || !target.closest) { return; }
        var button = target.closest('button, input[type="submit"], input[type="button"]');
        if (!button) { return; }
        var label = (button.innerText || button.value || '').toLowerCase();
        if (label.indexOf('sign in') >= 0 || label.indexOf('signin') >= 0 || label.indexOf('log in') >= 0 || label.indexOf('login') >= 0 || label.indexOf('continue') >= 0 || label.indexOf('next') >= 0 || label.indexOf('submit') >= 0) {
          submitCapture();
        }
      }, true);
    })();
    """#

    static func fillScript(username: String, password: String) -> String {
        "window.__slingFill(\(jsonLiteral(username)), \(jsonLiteral(password)));"
    }

    static let captureScript = "JSON.stringify(window.__slingCapture())"

    private static func jsonLiteral(_ value: String) -> String {
        guard let data = try? JSONEncoder().encode(value),
              let string = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return string
    }
}
