class RootCssVar extends HTMLElement {
    constructor() {
        super();
    }
    connectedCallback() {
        this.addEventListener('change', this.handleChange);
    }

    disconnectedCallback() {
        this.removeEventListener('change', this.handleChange);
    }

    handleChange = (event) => {
        const select = event.target.closest('select[data-var]');
        if (!select) return;

        const propName = select.dataset.var.trim();
        const value = select.value

        document.documentElement.style.setProperty(propName, value);
    };
}

customElements.define('root-css-var', RootCssVar);

class CtrlSubmit extends HTMLElement {
    constructor() {
        super();
    }
    connectedCallback() {
        this.addEventListener('keydown', this.handleKeyDown);
        this.addEventListener('submit', this.handleSubmit);
    }

    disconnectedCallback() {
        this.removeEventListener('keydown', this.handleKeyDown);
        this.removeEventListener('submit', this.handleSubmit);
    }

    handleKeyDown = (event) => {
        if (event.key !== 'Enter') return;
        if (!event.ctrlKey && !event.metaKey) return;
        if (event.isComposing) return;

        const form = this.querySelector('form');
        if (!form) return;

        event.preventDefault();
        form.requestSubmit();
    };

    handleSubmit = (event) => {
        const form = event.target;
        if (!form) return;

        queueMicrotask(() => {
            form.querySelectorAll('textarea').forEach((el) => {
                el.value = '';
            });
        });
    };
}

customElements.define('ctrl-submit', CtrlSubmit);

class ConfirmAction extends HTMLElement {
    constructor() {
        super();
    }
    connectedCallback() {
        this.addEventListener('click', this.handleEvent, true);
    }
    disconnectedCallback() {
        this.removeEventListener('click', this.handleEvent, true);
    }
    handleEvent(event) {
        const msg = this.getAttribute('message') || 'Are you sure?';
        if (!confirm(msg)) {
            event.preventDefault();
            event.stopPropagation();
        }
    }
}

customElements.define('confirm-action', ConfirmAction);

class DraggableItem extends HTMLElement {
    constructor() {
        super();
    }
    connectedCallback() {
        this.setAttribute('draggable', 'true');
        this.addEventListener('dragstart', this.handleDragStart);
    }

    handleDragStart = (event) => {
        if (!this.id) {
            throw new Error("id is required for draggable item")
        }
        event.dataTransfer.setData('text/plain', this.id);
        event.dataTransfer.dropEffect = 'move';
    }
}
customElements.define('draggable-item', DraggableItem);


class DropZone extends HTMLElement {
    constructor() {
        super();
    }
    connectedCallback() {
        this.addEventListener('dragover', this.handleDragOver);
    }

    handleDragOver = (event) => {
        event.preventDefault();
    }
}
customElements.define('drop-zone', DropZone);


class ConfirmDrop extends HTMLElement {
    constructor() {
        super();
    }
    connectedCallback() {
        this.addEventListener('drop', this.handleDrop, true);
    }

    disconnectedCallback() {
        this.removeEventListener('drop', this.handleDrop, true);
    }

    handleDrop = (event) => {
        const sourceId = event.dataTransfer.getData('text/plain');

        const target = event.target.closest('[id]');
        const targetId = target ? target.id : '';

        if (sourceId === targetId) {
            event.preventDefault();
            event.stopPropagation();
            return;
        }

        const msg = this.getAttribute('message') || 'Are you sure?';
        if (!confirm(msg)) {
            event.preventDefault();
            event.stopPropagation();
        }

        this.dispatchEvent(new CustomEvent('card-merged', {
            bubbles: true,
            composed: true,
            detail: { sourceId, targetId }
        }));
    }
}
customElements.define('confirm-drop', ConfirmDrop);

class AppTimer extends HTMLElement {
    constructor() {
        super();
    }
    connectedCallback() {
        const initialSeconds = Math.max(0, parseInt(this.getAttribute('seconds'), 10) || 0);
        this.endTime = Date.now() + initialSeconds * 1000;

        this.innerHTML = `<time aria-atomic="true"></time>`;
        this.timeEl = this.querySelector('time');

        this.tick();
        this.timer = setInterval(() => this.tick(), 250);
    }

    disconnectedCallback() {
        clearInterval(this.timer);
    }

    getRemainingSeconds() {
        return Math.max(0, Math.ceil((this.endTime - Date.now()) / 1000));
    }

    tick() {
        const remaining = this.getRemainingSeconds();
        this.updateDisplay(remaining);

        if (remaining <= 0) {
            this.dispatchEvent(new CustomEvent('timer-ended', {
                bubbles: true,
                composed: true
            }));
            clearInterval(this.timer);
        }
    }

    updateDisplay(secondsLeft) {
        const mins = Math.floor(secondsLeft / 60);
        const secs = secondsLeft % 60;

        this.timeEl.dateTime = `PT${secondsLeft}S`;
        this.timeEl.textContent = `${String(mins).padStart(2, '0')}:${String(secs).padStart(2, '0')}`;
    }
}

customElements.define('app-timer', AppTimer);