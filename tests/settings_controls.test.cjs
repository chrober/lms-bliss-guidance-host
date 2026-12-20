const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

// Exercise the shared browser script's real event handlers with a minimal DOM.
// The hosts pin this exact shared script through their UI parity tests.
class Element {
  constructor(id, attrs = {}) {
    this.id = id;
    this.attrs = attrs;
    this.handlers = {};
    this.value = '';
    this.checked = false;
    this.disabled = false;
    this.classes = new Set();
    this.classList = { toggle: (name, state) => state ? this.classes.add(name) : this.classes.delete(name) };
  }
  getAttribute(name) { return this.attrs[name] ?? null; }
  addEventListener(type, cb) { (this.handlers[type] ??= []).push(cb); }
  dispatchEvent(event) { event.target = this; for (const cb of this.handlers[event.type] ?? []) cb(event); }
  querySelectorAll() { return this.children || []; }
}
const field = new Element('influence');
field.type = 'number';
const inherit = new Element('inherit');
const dirty = new Element('dirty');
const origin = new Element('origin', {'data-guidance-origin-prefix': 'Effective value:'});
const reset = new Element('reset');
const button = new Element('button', {
  'data-guidance-inherited-field': 'influence', 'data-guidance-inherited-value': '-70',
  'data-guidance-inherited-marker': 'inherit', 'data-guidance-dirty-marker': 'dirty',
  'data-guidance-origin': 'origin', 'data-guidance-inherit-button': 'reset',
  'data-guidance-inherited-origin-label': 'Provider setting',
  'data-guidance-inherited-origin': 'provider_default',
  'data-guidance-host-origin-label': 'Host setting', 'data-guidance-host-origin': 'host_override',
  'data-guidance-origin-pending': '(pending)',
});
const checkbox = new Element('provider', {
  'data-guidance-provider-controls': 'controls', 'data-guidance-provider-controls-usable': '1',
});
const controls = new Element('controls');
controls.children = [field, button];
const elements = Object.fromEntries([field, inherit, dirty, origin, reset, button, checkbox, controls].map(e => [e.id, e]));
const root = new Element('root');
root.querySelectorAll = query => query === '[data-guidance-inherited-field]' ? [button]
  : query === '[data-guidance-provider-controls]' ? [checkbox] : [];
const context = {window: {}, document: {getElementById: id => elements[id]}, Event: class { constructor(type) { this.type = type; } }};
vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../HTML/settings/guidance-provider-controls.js'), 'utf8'), context);
const api = context.window.BlissGuidanceHostControls;
api.bindGuidanceInheritedDefaultButtons(root);
api.bindGuidanceInheritedMarkers(root);
api.bindGuidanceProviderControls(root);
assert(controls.classes.has('hidden'));
assert(field.disabled);
checkbox.checked = true;
checkbox.dispatchEvent({type:'change'});
assert(!controls.classes.has('hidden'));
assert(!field.disabled);
field.value = '-50';
field.dispatchEvent({type:'input'});
assert.equal(inherit.value, '0');
assert.equal(dirty.value, '1');
assert.equal(origin.textContent, 'Effective value: Host setting.');
assert(!reset.classes.has('hidden'));
let prevented = false;
button.dispatchEvent({type:'click', preventDefault() { prevented = true; }});
assert(prevented);
assert.equal(field.value, '-70');
assert.equal(inherit.value, '1');
assert.equal(dirty.value, '0');
assert.equal(origin.textContent, 'Effective value: Provider setting (pending).');
assert(reset.classes.has('hidden'));
checkbox.checked = false;
checkbox.dispatchEvent({type:'change'});
assert(controls.classes.has('hidden'));
assert(field.disabled);
console.log('Shared provider settings controls: toggle, override and inherited reset passed');
