// @vitest-environment jsdom
import { fireEvent, render, screen } from '@testing-library/react';
import { expect, it, vi } from 'vitest';
import { Button, Empty, Progress } from '../../src/components/ui';

it('offers a usable empty state action and an accessible progress value', () => {
  const action = vi.fn();
  render(<><Empty title="Chưa có tệp nguồn" action={<Button onClick={action}>Chọn tệp</Button>} />
    <Progress value={25} label="Tiến độ" /></>);
  fireEvent.click(screen.getByRole('button', { name: 'Chọn tệp' }));
  expect(action).toHaveBeenCalledOnce();
  expect(screen.getByText('Chưa có tệp nguồn')).toBeDefined();
  expect(screen.getByRole('progressbar', { name: 'Tiến độ' }).getAttribute('aria-valuenow')).toBe('25');
});
