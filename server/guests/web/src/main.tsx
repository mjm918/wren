import { IconContext } from '@phosphor-icons/react';
import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { App } from './App';
import './style.css';

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <IconContext value={{ weight: 'fill' }}>
      <App />
    </IconContext>
  </StrictMode>,
);
