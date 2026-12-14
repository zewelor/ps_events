// Toggle calendar visibility on mobile

(function() {
  'use strict';
  document.addEventListener('DOMContentLoaded', () => {
    const toggleBtn = document.getElementById('calendar-toggle');
    const calendarWrapper = document.getElementById('calendar-wrapper');
    if (!toggleBtn || !calendarWrapper) return;

    function updateText() {
      const expanded = !calendarWrapper.classList.contains('hidden');
      toggleBtn.setAttribute('aria-expanded', expanded);
      toggleBtn.textContent = expanded ? 'Esconder calendário' : 'Mostrar calendário';
    }

    toggleBtn.addEventListener('click', () => {
      calendarWrapper.classList.toggle('hidden');
      updateText();
    });

    updateText();
  });
})();
