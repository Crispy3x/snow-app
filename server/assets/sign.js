// The quote signing page (/q/<token>): draw a signature on the canvas (finger, pen or mouse), keep the strokes, and put
// the picture (PNG) and the strokes in the form when it is sent. Also shows the season total for the ticked options.
// No outside code: served from this server only (Content-Security-Policy script-src 'self').
(function () {
  var form = document.getElementById('signform');
  var canvas = document.getElementById('sig');
  if (!form || !canvas) return;
  var ctx = canvas.getContext('2d');
  var strokes = [];
  var current = null;

  function reset() {
    ctx.fillStyle = '#ffffff';
    ctx.fillRect(0, 0, canvas.width, canvas.height);
    ctx.strokeStyle = '#111111';
    ctx.lineWidth = 3;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    strokes = [];
  }
  reset();

  function point(e) {
    var r = canvas.getBoundingClientRect();
    var x = Math.min(Math.max((e.clientX - r.left) / r.width, 0), 1);
    var y = Math.min(Math.max((e.clientY - r.top) / r.height, 0), 1);
    return [Math.round(x * 1000), Math.round(y * 1000)];
  }
  function draw(a, b) {
    ctx.beginPath();
    ctx.moveTo(a[0] / 1000 * canvas.width, a[1] / 1000 * canvas.height);
    ctx.lineTo(b[0] / 1000 * canvas.width, b[1] / 1000 * canvas.height);
    ctx.stroke();
  }
  canvas.addEventListener('pointerdown', function (e) {
    e.preventDefault();
    if (strokes.length >= 60) return;
    canvas.setPointerCapture(e.pointerId);
    current = [point(e)];
    strokes.push(current);
    draw(current[0], current[0]);
  });
  canvas.addEventListener('pointermove', function (e) {
    if (!current) return;
    e.preventDefault();
    var p = point(e);
    var last = current[current.length - 1];
    if (Math.abs(p[0] - last[0]) + Math.abs(p[1] - last[1]) < 4 || current.length >= 400) return;
    current.push(p);
    draw(last, p);
  });
  function end() { current = null; }
  canvas.addEventListener('pointerup', end);
  canvas.addEventListener('pointercancel', end);
  canvas.addEventListener('pointerleave', end);
  document.getElementById('clearsig').addEventListener('click', reset);

  form.addEventListener('submit', function (e) {
    var points = strokes.reduce(function (n, s) { return n + s.length; }, 0);
    if (points < 5) {
      e.preventDefault();
      alert('Please draw your signature in the box.');
      return;
    }
    document.getElementById('sigdata').value = canvas.toDataURL('image/png');
    document.getElementById('sigstrokes').value = JSON.stringify(strokes);
    document.getElementById('signbtn').disabled = true;
  });

  // The season total with the ticked optional items.
  var total = document.getElementById('seasontotal');
  if (total) {
    var currency = form.getAttribute('data-currency') || 'USD';
    var minor = parseInt(form.getAttribute('data-minor') || '2', 10);
    var boxes = form.querySelectorAll('input[name="opt"]');
    var base = parseInt(form.getAttribute('data-base') || '0', 10);
    var start = 0;
    boxes.forEach(function (b) { if (b.checked) start += parseInt(b.getAttribute('data-committed') || '0', 10); });
    var fixed = base - start;
    function update() {
      var sum = fixed;
      boxes.forEach(function (b) { if (b.checked) sum += parseInt(b.getAttribute('data-committed') || '0', 10); });
      try {
        total.textContent = new Intl.NumberFormat('en', { style: 'currency', currency: currency, minimumFractionDigits: minor, maximumFractionDigits: minor }).format(sum / Math.pow(10, minor));
      } catch (err) { /* keep the server's text */ }
    }
    boxes.forEach(function (b) { b.addEventListener('change', update); });
  }
})();
